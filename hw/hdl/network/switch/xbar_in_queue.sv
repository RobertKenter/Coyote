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
 * @brief   Store-and-forward input queue of the switch crossbar, one per ingress vFPGA
 *
 * Write side (from the ingress vFPGA):
 *  - A frame is only started if a maximum-size frame fits and a descriptor is free; until then
 *    s_tready is low at the start of the frame (back-pressure to the vFPGA, never a drop).
 *  - The port mask (s_tdest), the metadata (s_tuser) and the error flag (s_err) are sampled on
 *    the tlast beat. The mask loses the bits of ports that are down and this input's own bit
 *    (unless hairpin_en).
 *  - On tlast the frame is committed (descriptor pushed), or rolled back and counted as one of:
 *    ev_drop_dcpl (decoupled, or crossbar disabled, during the frame), ev_drop_mtu (longer than
 *    MAX_BYTES), ev_drop_err (s_err), ev_drop_nodest (empty mask).
 *  - While decoupled, every beat is accepted and discarded; frame boundaries are still tracked.
 *
 * Read side (to the allocator and the fabric): the head descriptor (d_*, d_pop) and the head
 * beat (b_*, b_pop), separately. Frames leave in commit order, so when no frame of this input
 * is in transfer, the head beat is the first beat of the head descriptor's frame.
 */
module xbar_in_queue #(
    parameter integer N          = 4,      // crossbar ports (mask width)
    parameter integer PORT       = 0,      // this input's number
    parameter integer DATA_BITS  = 512,
    parameter integer META_BITS  = 64,
    parameter integer DEPTH      = 512,    // beats, power of 2
    parameter integer DESC_DEPTH = 64,     // frames, power of 2
    parameter integer MAX_BYTES  = 9216,
    parameter integer LEN_BITS   = 14,
    parameter integer BEAT_BITS  = 8       // holds MAX_BYTES / (DATA_BITS / 8)
) (
    input  logic                    aclk,
    input  logic                    aresetn,

    // From the ingress vFPGA
    input  logic                    s_tvalid,
    output logic                    s_tready,
    input  logic [DATA_BITS-1:0]    s_tdata,
    input  logic [DATA_BITS/8-1:0]  s_tkeep,
    input  logic                    s_tlast,
    input  logic [N-1:0]            s_tdest,
    input  logic [META_BITS-1:0]    s_tuser,
    input  logic                    s_err,

    // Control
    input  logic                    enable,
    input  logic                    dcpl,
    input  logic [N-1:0]            port_up,
    input  logic                    hairpin_en,

    // Head descriptor
    output logic                    d_valid,
    output logic [N-1:0]            d_mask,
    output logic [BEAT_BITS-1:0]    d_beats,
    output logic [LEN_BITS-1:0]     d_len,
    output logic [META_BITS-1:0]    d_meta,
    input  logic                    d_pop,

    // Head beat
    output logic                    b_valid,
    output logic [DATA_BITS-1:0]    b_data,
    output logic                    b_last,
    input  logic                    b_pop,

    // Events, one cycle per frame
    output logic                    ev_commit,
    output logic                    ev_drop_err,
    output logic                    ev_drop_mtu,
    output logic                    ev_drop_nodest,
    output logic                    ev_drop_dcpl
);

localparam integer BYTES = DATA_BITS / 8;
localparam integer MAX_BEATS = (MAX_BYTES + BYTES - 1) / BYTES;
localparam integer PTR_BITS = $clog2(DEPTH) + 1;
localparam integer DESC_BITS = N + BEAT_BITS + LEN_BITS + META_BITS;

if (MAX_BEATS >= 2 ** BEAT_BITS) $error("xbar_in_queue: BEAT_BITS too small for MAX_BYTES");
if (MAX_BYTES >= 2 ** LEN_BITS) $error("xbar_in_queue: LEN_BITS too small for MAX_BYTES");
if (DEPTH < 2 * MAX_BEATS) $error("xbar_in_queue: DEPTH below two maximum frames");

// ----------------------------------------------------------------------------------------------
// Write side
// ----------------------------------------------------------------------------------------------
logic [PTR_BITS-1:0] wr_ptr;        // next write address, inside the open frame
logic [PTR_BITS-1:0] cm_ptr;        // end of the committed data = start of the open frame
logic [PTR_BITS-1:0] rd_ptr;        // from the beat buffer: entries before it are free
logic [PTR_BITS-1:0] used;
logic in_frame;                     // the open frame has started (no tlast yet)
logic discard;                      // the open frame is being discarded (decoupled or disabled)
logic oversize;                     // the open frame is longer than MAX_BEATS
logic [BEAT_BITS-1:0] beats;        // beats of the open frame written so far

logic [$clog2(DESC_DEPTH):0] dq_count;
logic dq_full;

logic hs, sof_ok, discard_now, over_now, wr_beat;
logic [N-1:0] mask_eff;
logic [LEN_BITS-1:0] len_now;
logic commit, drop;

assign used = wr_ptr - rd_ptr;
// Room for a whole maximum frame and a free descriptor at the start of a frame
assign sof_ok = ((PTR_BITS)'(DEPTH) - used >= (PTR_BITS)'(MAX_BEATS)) && !dq_full;

assign s_tready = in_frame || dcpl || !enable || sof_ok;
assign hs = s_tvalid && s_tready;

assign discard_now = in_frame ? (discard || dcpl) : (dcpl || !enable);
assign over_now = oversize || (beats == (BEAT_BITS)'(MAX_BEATS));
assign wr_beat = hs && !discard_now && !over_now;

assign mask_eff = s_tdest & port_up & (hairpin_en ? {N{1'b1}} : ~(N'(1) << PORT));
assign len_now = LEN_BITS'(beats) * LEN_BITS'(BYTES) + LEN_BITS'($countones(s_tkeep));

assign commit = hs && s_tlast && !discard_now && !over_now && !s_err && (mask_eff != '0);
assign drop = hs && s_tlast && !commit;

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        wr_ptr <= '0;
        cm_ptr <= '0;
        in_frame <= 1'b0;
        discard <= 1'b0;
        oversize <= 1'b0;
        beats <= '0;
    end
    else if (hs) begin
        if (s_tlast) begin
            in_frame <= 1'b0;
            discard <= 1'b0;
            oversize <= 1'b0;
            beats <= '0;
            if (commit) begin
                wr_ptr <= wr_ptr + 1'b1;
                cm_ptr <= wr_ptr + 1'b1;
            end
            else begin
                wr_ptr <= cm_ptr;   // roll back
            end
        end
        else begin
            in_frame <= 1'b1;
            discard <= discard_now;
            oversize <= over_now;
            if (wr_beat) begin
                wr_ptr <= wr_ptr + 1'b1;
                beats <= beats + 1'b1;
            end
        end
    end
end

assign ev_commit = commit;
assign ev_drop_dcpl = drop && discard_now;
assign ev_drop_mtu = drop && !discard_now && over_now;
assign ev_drop_err = drop && !discard_now && !over_now && s_err;
assign ev_drop_nodest = drop && !discard_now && !over_now && !s_err;

// ----------------------------------------------------------------------------------------------
// Storage
// ----------------------------------------------------------------------------------------------
logic [DATA_BITS:0] b_head;

xbar_beat_buf #(
    .WIDTH(DATA_BITS + 1),
    .DEPTH(DEPTH)
) inst_buf (
    .aclk(aclk),
    .aresetn(aresetn),
    .wr_en(wr_beat),
    .wr_ptr(wr_ptr),
    .wr_data({s_tlast, s_tdata}),
    .rd_limit(cm_ptr),
    .rd_ptr(rd_ptr),
    .head_valid(b_valid),
    .head_data(b_head),
    .pop(b_pop)
);

assign b_data = b_head[DATA_BITS-1:0];
assign b_last = b_head[DATA_BITS];

logic [DESC_BITS-1:0] dq_head;

xbar_fifo #(
    .WIDTH(DESC_BITS),
    .DEPTH(DESC_DEPTH)
) inst_desc (
    .aclk(aclk),
    .aresetn(aresetn),
    .wr(commit),
    .wr_data({mask_eff, BEAT_BITS'(beats + 1'b1), len_now, s_tuser}),
    .rd(d_pop),
    .rd_data(dq_head),
    .count(dq_count),
    .empty(),
    .full(dq_full)
);

assign d_valid = (dq_count != '0);
assign {d_mask, d_beats, d_len, d_meta} = dq_head;

endmodule
