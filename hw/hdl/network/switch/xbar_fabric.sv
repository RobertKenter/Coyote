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
 * @brief   Data path of the switch crossbar: one N:1 multiplexer per output, then PIPE register stages
 *
 * Output j takes the beat that its owner (from xbar_alloc) pops in this cycle. One beat of a
 * multicast frame reaches all outputs in its mask in the same cycle. There is no back-pressure:
 * the allocator reserved room for the whole frame in each output queue. The stages carry valid,
 * so they need no reset of the data.
 */
module xbar_fabric #(
    parameter integer N         = 4,
    parameter integer DATA_BITS = 512,
    parameter integer PIPE      = 2,    // at least 1
    parameter integer SRC_BITS  = (N > 1) ? $clog2(N) : 1
) (
    input  logic                            aclk,
    input  logic                            aresetn,

    // Per input: the beat leaving in this cycle
    input  logic [N-1:0]                    b_pop,
    input  logic [N-1:0][DATA_BITS-1:0]     b_data,
    input  logic [N-1:0]                    b_last,

    // Per output: owner
    input  logic [N-1:0]                    o_busy,
    input  logic [N-1:0][SRC_BITS-1:0]      o_owner,

    // Per output: beat into the output queue
    output logic [N-1:0]                    f_valid,
    output logic [N-1:0][DATA_BITS-1:0]     f_data,
    output logic [N-1:0]                    f_last
);

if (PIPE < 1) $error("xbar_fabric: PIPE must be at least 1");

logic [PIPE-1:0][N-1:0] v_q;
logic [PIPE-1:0][N-1:0][DATA_BITS-1:0] d_q;
logic [PIPE-1:0][N-1:0] l_q;

always_ff @(posedge aclk) begin
    for (int j = 0; j < N; j++) begin
        d_q[0][j] <= b_data[o_owner[j]];
        l_q[0][j] <= b_last[o_owner[j]];
    end
    for (int s = 1; s < PIPE; s++) begin
        d_q[s] <= d_q[s-1];
        l_q[s] <= l_q[s-1];
    end
end

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        v_q <= '0;
    end
    else begin
        for (int j = 0; j < N; j++) begin
            v_q[0][j] <= o_busy[j] && b_pop[o_owner[j]];
        end
        for (int s = 1; s < PIPE; s++) begin
            v_q[s] <= v_q[s-1];
        end
    end
end

assign f_valid = v_q[PIPE-1];
assign f_data = d_q[PIPE-1];
assign f_last = l_q[PIPE-1];

endmodule
