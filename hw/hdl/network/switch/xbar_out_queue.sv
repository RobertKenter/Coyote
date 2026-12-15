/**
 * This file is part of the Coyote <https://github.com/fpgasystems/Coyote>
 *
 * MIT Licence
 * Copyright (c) 2026, Systems Group, ETH Zurich
 * All rights reserved.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:

 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.

 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

`timescale 1ns / 1ps

/**
 * @brief   Output queue of the switch crossbar, one per egress vFPGA
 *
 * Admission by length: the allocator only grants a frame to this output if cr_beats covers the
 * whole frame and cr_desc is set. The grant (g_*) reserves the room and pushes the frame's
 * descriptor at once; the beats follow from the fabric (f_*) a few cycles later, gap-free.
 * Nothing that was granted is ever dropped here, so no rollback is needed.
 *
 * Dequeue is cut-through: a frame starts towards the egress vFPGA as soon as its first beat is
 * in the queue. tkeep of the last beat is rebuilt from the length; m_tuser, m_len and m_src
 * are constant over the frame.
 *
 * Flush: a frame that starts while the egress vFPGA is decoupled (dcpl), or during which dcpl
 * rises, is read out and discarded (ev_flush), so the crossbar keeps running.
 */
module xbar_out_queue #(
    parameter integer DATA_BITS  = 512,
    parameter integer META_BITS  = 64,
    parameter integer DEPTH      = 512,    // beats, power of 2
    parameter integer DESC_DEPTH = 64,     // frames, power of 2
    parameter integer LEN_BITS   = 14,
    parameter integer BEAT_BITS  = 8,
    parameter integer SRC_BITS   = 2,
    parameter integer PTR_BITS   = $clog2(DEPTH) + 1
) (
    input  logic                    aclk,
    input  logic                    aresetn,

    // Room, to the allocator
    output logic [PTR_BITS-1:0]     cr_beats,
    output logic                    cr_desc,

    // Grant from the allocator: reserve the room, push the descriptor
    input  logic                    g_valid,
    input  logic [BEAT_BITS-1:0]    g_beats,
    input  logic [LEN_BITS-1:0]     g_len,
    input  logic [META_BITS-1:0]    g_meta,
    input  logic [SRC_BITS-1:0]     g_src,

    // Beats from the fabric
    input  logic                    f_valid,
    input  logic [DATA_BITS-1:0]    f_data,
    input  logic                    f_last,

    // To the egress vFPGA
    output logic                    m_tvalid,
    input  logic                    m_tready,
    output logic [DATA_BITS-1:0]    m_tdata,
    output logic [DATA_BITS/8-1:0]  m_tkeep,
    output logic                    m_tlast,
    output logic [META_BITS-1:0]    m_tuser,
    output logic [LEN_BITS-1:0]     m_len,
    output logic [SRC_BITS-1:0]     m_src,

    input  logic                    dcpl,

    // Events, one cycle per frame
    output logic                    ev_frame,   // granted to this output
    output logic                    ev_flush    // discarded because the egress vFPGA is decoupled
);

localparam integer BYTES = DATA_BITS / 8;
localparam integer KEEP_SEL = $clog2(BYTES);
localparam integer DESC_BITS = LEN_BITS + META_BITS + SRC_BITS;

// ----------------------------------------------------------------------------------------------
// Room and write side
// ----------------------------------------------------------------------------------------------
logic [PTR_BITS-1:0] resv_ptr;      // end of the reserved room
logic [PTR_BITS-1:0] wr_ptr;        // next write address
logic [PTR_BITS-1:0] rd_ptr;        // from the beat buffer: entries before it are free
logic [$clog2(DESC_DEPTH):0] dq_count;
logic dq_full;

assign cr_beats = (PTR_BITS)'(DEPTH) - (resv_ptr - rd_ptr);
assign cr_desc = !dq_full;

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        resv_ptr <= '0;
        wr_ptr <= '0;
    end
    else begin
        if (g_valid) resv_ptr <= resv_ptr + (PTR_BITS)'(g_beats);
        if (f_valid) wr_ptr <= wr_ptr + 1'b1;
    end
end

assign ev_frame = g_valid;

// ----------------------------------------------------------------------------------------------
// Storage
// ----------------------------------------------------------------------------------------------
logic b_valid, b_last, b_pop;
logic [DATA_BITS-1:0] b_data;
logic [DATA_BITS:0] b_head;

xbar_beat_buf #(
    .WIDTH(DATA_BITS + 1),
    .DEPTH(DEPTH)
) inst_buf (
    .aclk(aclk),
    .aresetn(aresetn),
    .wr_en(f_valid),
    .wr_ptr(wr_ptr),
    .wr_data({f_last, f_data}),
    .rd_limit(wr_ptr),
    .rd_ptr(rd_ptr),
    .head_valid(b_valid),
    .head_data(b_head),
    .pop(b_pop)
);

assign b_data = b_head[DATA_BITS-1:0];
assign b_last = b_head[DATA_BITS];

logic [DESC_BITS-1:0] dq_head;
logic d_valid, d_pop;
logic [LEN_BITS-1:0] d_len;
logic [META_BITS-1:0] d_meta;
logic [SRC_BITS-1:0] d_src;

xbar_fifo #(
    .WIDTH(DESC_BITS),
    .DEPTH(DESC_DEPTH)
) inst_desc (
    .aclk(aclk),
    .aresetn(aresetn),
    .wr(g_valid),
    .wr_data({g_len, g_meta, g_src}),
    .rd(d_pop),
    .rd_data(dq_head),
    .count(dq_count),
    .empty(),
    .full(dq_full)
);

assign d_valid = (dq_count != '0);
assign {d_len, d_meta, d_src} = dq_head;

// ----------------------------------------------------------------------------------------------
// Read side
// ----------------------------------------------------------------------------------------------
logic in_frame, flush;
logic flush_now, hs;
logic [KEEP_SEL-1:0] rem;

assign flush_now = in_frame ? (flush || dcpl) : dcpl;
assign hs = b_valid && d_valid && (m_tready || flush_now);
assign b_pop = hs;
assign d_pop = hs && b_last;

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        in_frame <= 1'b0;
        flush <= 1'b0;
    end
    else if (hs) begin
        in_frame <= !b_last;
        flush <= b_last ? 1'b0 : flush_now;
    end
end

assign ev_flush = hs && b_last && flush_now;

assign rem = d_len[KEEP_SEL-1:0];

assign m_tvalid = b_valid && d_valid && !flush_now;
assign m_tdata = b_data;
assign m_tlast = b_last;
assign m_tkeep = (b_last && rem != '0) ? ~({BYTES{1'b1}} << rem) : {BYTES{1'b1}};
assign m_tuser = d_meta;
assign m_len = d_len;
assign m_src = d_src;

endmodule
