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
 * @brief   Frame-level allocator of the switch crossbar
 *
 * Decides, at frame boundaries, which input sends its head frame to which outputs, and keeps
 * that assignment until the frame's last beat. A frame with several bits in its mask
 * (multicast) is granted only when all its outputs are free and have room; the input then sends
 * each beat once and the fabric copies it to all of them.
 *
 * Round-robin with reservation: the inputs are visited from a rotating pointer. The first input
 * that requests (the one with the highest priority) reserves its outputs if it cannot be granted,
 * so lower-priority inputs cannot take them, and it keeps the highest priority until it is
 * granted. Lower-priority inputs are granted greedily on the remaining outputs.
 *
 * Back to back: an input or output whose current frame sends its last beat in this cycle counts
 * as free, so the next frame follows without an idle cycle.
 *
 * Room: an output is only granted if its output queue has room for the whole frame (cr_beats,
 * cr_desc). A frame waits for room; it is not dropped (the drop policy comes later).
 */
module xbar_alloc #(
    parameter integer N         = 4,
    parameter integer BEAT_BITS = 8,
    parameter integer CR_BITS   = 10,
    parameter integer SRC_BITS  = (N > 1) ? $clog2(N) : 1
) (
    input  logic                            aclk,
    input  logic                            aresetn,

    // Per input: head descriptor and head beat
    input  logic [N-1:0]                    d_valid,
    input  logic [N-1:0][N-1:0]             d_mask,
    input  logic [N-1:0][BEAT_BITS-1:0]     d_beats,
    output logic [N-1:0]                    d_pop,      // granted: the descriptor leaves
    input  logic [N-1:0]                    b_valid,
    input  logic [N-1:0]                    b_last,
    output logic [N-1:0]                    b_pop,      // a beat leaves towards the fabric

    // Per output: room in the output queue
    input  logic [N-1:0][CR_BITS-1:0]       cr_beats,
    input  logic [N-1:0]                    cr_desc,

    // Per output: grant (descriptor push into the output queue)
    output logic [N-1:0]                    g_valid,
    output logic [N-1:0][SRC_BITS-1:0]      g_src,

    // Per output: current owner, for the fabric
    output logic [N-1:0]                    o_busy,
    output logic [N-1:0][SRC_BITS-1:0]      o_owner
);

// State
logic [N-1:0] active;                       // input i is sending a frame
logic [N-1:0] busy;                         // output j receives a frame
logic [N-1:0][SRC_BITS-1:0] owner;          // from this input
logic [SRC_BITS-1:0] ptr;                   // input with the highest priority

// Per cycle
logic [N-1:0] last_pop, in_free, req;
logic [N-1:0] out_free;
logic [N-1:0][N-1:0] room;                  // room[i][j]: output j has room for input i's frame
logic [N-1:0] gnt;

assign b_pop = active & b_valid;
assign last_pop = b_pop & b_last;
assign in_free = ~active | last_pop;

// An idle input requests once its first beat is in the read-ahead; a busy one may chain its
// next frame to the last beat of the current one (that frame is committed, so its beats follow)
assign req = d_valid & in_free & (active | b_valid);

always_comb begin
    for (int j = 0; j < N; j++) begin
        out_free[j] = !busy[j] || last_pop[owner[j]];
    end
    for (int i = 0; i < N; i++) begin
        for (int j = 0; j < N; j++) begin
            room[i][j] = cr_desc[j] && (cr_beats[j] >= CR_BITS'(d_beats[i]));
        end
    end
end

// Grant
logic first_found, first_granted;
logic [SRC_BITS-1:0] first_idx;

always_comb begin
    logic [N-1:0] claimed, reserved;
    int i;

    gnt = '0;
    claimed = '0;
    reserved = '0;
    first_found = 1'b0;
    first_granted = 1'b0;
    first_idx = ptr;

    for (int k = 0; k < N; k++) begin
        i = (int'(ptr) + k) % N;
        if (req[i]) begin
            if (((d_mask[i] & ~(out_free & ~claimed & ~reserved)) == '0) &&
                ((d_mask[i] & ~room[i]) == '0)) begin
                gnt[i] = 1'b1;
                claimed = claimed | d_mask[i];
                if (!first_found) first_granted = 1'b1;
            end
            else if (!first_found) begin
                reserved = d_mask[i];
            end
            if (!first_found) begin
                first_found = 1'b1;
                first_idx = SRC_BITS'(i);
            end
        end
    end
end

assign d_pop = gnt;

always_comb begin
    g_valid = '0;
    g_src = '0;
    for (int i = 0; i < N; i++) begin
        for (int j = 0; j < N; j++) begin
            if (gnt[i] && d_mask[i][j]) begin
                g_valid[j] = 1'b1;
                g_src[j] = SRC_BITS'(i);
            end
        end
    end
end

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        active <= '0;
        busy <= '0;
        owner <= '0;
        ptr <= '0;
    end
    else begin
        for (int i = 0; i < N; i++) begin
            if (gnt[i]) active[i] <= 1'b1;
            else if (last_pop[i]) active[i] <= 1'b0;
        end
        for (int j = 0; j < N; j++) begin
            if (g_valid[j]) begin
                busy[j] <= 1'b1;
                owner[j] <= g_src[j];
            end
            else if (busy[j] && last_pop[owner[j]]) begin
                busy[j] <= 1'b0;
            end
        end
        if (first_found) begin
            ptr <= first_granted ? ((first_idx == SRC_BITS'(N - 1)) ? '0 : first_idx + 1'b1) : first_idx;
        end
    end
end

assign o_busy = busy;
assign o_owner = owner;

endmodule
