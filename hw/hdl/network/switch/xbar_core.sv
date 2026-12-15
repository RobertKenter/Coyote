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
 * @brief   N x N crossbar of the switch: input queues, allocator, fabric, output queues
 *
 * Input i comes from the ingress vFPGA of port i, output j goes to the egress vFPGA of port j.
 * Frames are switched whole: store-and-forward at the inputs, one frame per output at a time,
 * back to back, multicast by port mask. See PLAN_crossbar.md section 2 and xbar_spec.md.
 *
 * The core has plain ports and no Coyote package dependencies, so it can be simulated and
 * synthesised on its own. tuser is opaque here; net_switch_top maps it to net_meta_t and adds
 * m_len and m_src to it.
 */
module xbar_core #(
    parameter integer N             = 4,
    parameter integer DATA_BITS     = 512,
    parameter integer META_BITS     = 64,
    parameter integer IQ_DEPTH      = 512,     // beats per input queue, power of 2
    parameter integer OQ_DEPTH      = 512,     // beats per output queue, power of 2
    parameter integer IQ_DESC_DEPTH = 64,      // frames per input queue, power of 2
    parameter integer OQ_DESC_DEPTH = 64,      // frames per output queue, power of 2
    parameter integer MAX_BYTES     = 9216,
    parameter integer PIPE          = 2,       // fabric register stages
    parameter integer LEN_BITS      = 14,
    parameter integer BEAT_BITS     = 8,
    parameter integer SRC_BITS      = (N > 1) ? $clog2(N) : 1
) (
    input  logic                            aclk,
    input  logic                            aresetn,

    // From the ingress vFPGAs
    input  logic [N-1:0]                    s_tvalid,
    output logic [N-1:0]                    s_tready,
    input  logic [N-1:0][DATA_BITS-1:0]     s_tdata,
    input  logic [N-1:0][DATA_BITS/8-1:0]   s_tkeep,
    input  logic [N-1:0]                    s_tlast,
    input  logic [N-1:0][N-1:0]             s_tdest,    // port mask, on tlast
    input  logic [N-1:0][META_BITS-1:0]     s_tuser,    // on tlast
    input  logic [N-1:0]                    s_err,      // on tlast: drop

    // To the egress vFPGAs
    output logic [N-1:0]                    m_tvalid,
    input  logic [N-1:0]                    m_tready,
    output logic [N-1:0][DATA_BITS-1:0]     m_tdata,
    output logic [N-1:0][DATA_BITS/8-1:0]   m_tkeep,
    output logic [N-1:0]                    m_tlast,
    output logic [N-1:0][META_BITS-1:0]     m_tuser,
    output logic [N-1:0][LEN_BITS-1:0]      m_len,
    output logic [N-1:0][SRC_BITS-1:0]      m_src,

    // Control
    input  logic                            enable,
    input  logic [N-1:0]                    in_dcpl,    // ingress vFPGA decoupled
    input  logic [N-1:0]                    out_dcpl,   // egress vFPGA decoupled
    input  logic [N-1:0]                    port_up,
    input  logic [N-1:0]                    hairpin_en,

    // Events, one cycle per frame (counted in switch_csr)
    output logic [N-1:0]                    ev_iq_frame,
    output logic [N-1:0]                    ev_drop_err,
    output logic [N-1:0]                    ev_drop_mtu,
    output logic [N-1:0]                    ev_drop_nodest,
    output logic [N-1:0]                    ev_drop_dcpl,
    output logic [N-1:0]                    ev_oq_frame,
    output logic [N-1:0]                    ev_oq_flush
);

localparam integer CR_BITS = $clog2(OQ_DEPTH) + 1;

// Input queues -> allocator, fabric
logic [N-1:0] d_valid, d_pop;
logic [N-1:0][N-1:0] d_mask;
logic [N-1:0][BEAT_BITS-1:0] d_beats;
logic [N-1:0][LEN_BITS-1:0] d_len;
logic [N-1:0][META_BITS-1:0] d_meta;
logic [N-1:0] b_valid, b_last, b_pop;
logic [N-1:0][DATA_BITS-1:0] b_data;

// Allocator -> output queues, fabric
logic [N-1:0] g_valid;
logic [N-1:0][SRC_BITS-1:0] g_src;
logic [N-1:0][CR_BITS-1:0] cr_beats;
logic [N-1:0] cr_desc;
logic [N-1:0] o_busy;
logic [N-1:0][SRC_BITS-1:0] o_owner;

// Fabric -> output queues
logic [N-1:0] f_valid, f_last;
logic [N-1:0][DATA_BITS-1:0] f_data;

for (genvar i = 0; i < N; i++) begin : g_in
    xbar_in_queue #(
        .N(N),
        .PORT(i),
        .DATA_BITS(DATA_BITS),
        .META_BITS(META_BITS),
        .DEPTH(IQ_DEPTH),
        .DESC_DEPTH(IQ_DESC_DEPTH),
        .MAX_BYTES(MAX_BYTES),
        .LEN_BITS(LEN_BITS),
        .BEAT_BITS(BEAT_BITS)
    ) inst_iq (
        .aclk(aclk),
        .aresetn(aresetn),
        .s_tvalid(s_tvalid[i]),
        .s_tready(s_tready[i]),
        .s_tdata(s_tdata[i]),
        .s_tkeep(s_tkeep[i]),
        .s_tlast(s_tlast[i]),
        .s_tdest(s_tdest[i]),
        .s_tuser(s_tuser[i]),
        .s_err(s_err[i]),
        .enable(enable),
        .dcpl(in_dcpl[i]),
        .port_up(port_up),
        .hairpin_en(hairpin_en[i]),
        .d_valid(d_valid[i]),
        .d_mask(d_mask[i]),
        .d_beats(d_beats[i]),
        .d_len(d_len[i]),
        .d_meta(d_meta[i]),
        .d_pop(d_pop[i]),
        .b_valid(b_valid[i]),
        .b_data(b_data[i]),
        .b_last(b_last[i]),
        .b_pop(b_pop[i]),
        .ev_commit(ev_iq_frame[i]),
        .ev_drop_err(ev_drop_err[i]),
        .ev_drop_mtu(ev_drop_mtu[i]),
        .ev_drop_nodest(ev_drop_nodest[i]),
        .ev_drop_dcpl(ev_drop_dcpl[i])
    );
end

xbar_alloc #(
    .N(N),
    .BEAT_BITS(BEAT_BITS),
    .CR_BITS(CR_BITS),
    .SRC_BITS(SRC_BITS)
) inst_alloc (
    .aclk(aclk),
    .aresetn(aresetn),
    .d_valid(d_valid),
    .d_mask(d_mask),
    .d_beats(d_beats),
    .d_pop(d_pop),
    .b_valid(b_valid),
    .b_last(b_last),
    .b_pop(b_pop),
    .cr_beats(cr_beats),
    .cr_desc(cr_desc),
    .g_valid(g_valid),
    .g_src(g_src),
    .o_busy(o_busy),
    .o_owner(o_owner)
);

xbar_fabric #(
    .N(N),
    .DATA_BITS(DATA_BITS),
    .PIPE(PIPE),
    .SRC_BITS(SRC_BITS)
) inst_fabric (
    .aclk(aclk),
    .aresetn(aresetn),
    .b_pop(b_pop),
    .b_data(b_data),
    .b_last(b_last),
    .o_busy(o_busy),
    .o_owner(o_owner),
    .f_valid(f_valid),
    .f_data(f_data),
    .f_last(f_last)
);

for (genvar j = 0; j < N; j++) begin : g_out
    xbar_out_queue #(
        .DATA_BITS(DATA_BITS),
        .META_BITS(META_BITS),
        .DEPTH(OQ_DEPTH),
        .DESC_DEPTH(OQ_DESC_DEPTH),
        .LEN_BITS(LEN_BITS),
        .BEAT_BITS(BEAT_BITS),
        .SRC_BITS(SRC_BITS)
    ) inst_oq (
        .aclk(aclk),
        .aresetn(aresetn),
        .cr_beats(cr_beats[j]),
        .cr_desc(cr_desc[j]),
        .g_valid(g_valid[j]),
        .g_beats(d_beats[g_src[j]]),
        .g_len(d_len[g_src[j]]),
        .g_meta(d_meta[g_src[j]]),
        .g_src(g_src[j]),
        .f_valid(f_valid[j]),
        .f_data(f_data[j]),
        .f_last(f_last[j]),
        .m_tvalid(m_tvalid[j]),
        .m_tready(m_tready[j]),
        .m_tdata(m_tdata[j]),
        .m_tkeep(m_tkeep[j]),
        .m_tlast(m_tlast[j]),
        .m_tuser(m_tuser[j]),
        .m_len(m_len[j]),
        .m_src(m_src[j]),
        .dcpl(out_dcpl[j]),
        .ev_frame(ev_oq_frame[j]),
        .ev_flush(ev_oq_flush[j])
    );
end

endmodule
