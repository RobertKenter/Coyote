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
 * @brief   Small first-word-fall-through FIFO for the switch crossbar
 *
 * Holds descriptors and the prefetched beats of xbar_beat_buf. The head is visible on rd_data
 * whenever count > 0. The user must not write when full or read when empty; both are checked
 * only in simulation. Storage is an array without reset (LUT RAM or registers).
 */
module xbar_fifo #(
    parameter integer WIDTH = 64,
    parameter integer DEPTH = 4     // power of 2, at least 2
) (
    input  logic                      aclk,
    input  logic                      aresetn,

    input  logic                      wr,
    input  logic [WIDTH-1:0]          wr_data,

    input  logic                      rd,
    output logic [WIDTH-1:0]          rd_data,

    output logic [$clog2(DEPTH):0]    count,
    output logic                      empty,
    output logic                      full
);

localparam integer ADDR_BITS = $clog2(DEPTH);

logic [WIDTH-1:0] mem [DEPTH];
logic [ADDR_BITS-1:0] wr_addr, rd_addr;

assign empty = (count == 0);
assign full = (count == (ADDR_BITS+1)'(DEPTH));
assign rd_data = mem[rd_addr];

always_ff @(posedge aclk) begin
    if (wr) mem[wr_addr] <= wr_data;
end

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        wr_addr <= '0;
        rd_addr <= '0;
        count <= '0;
    end
    else begin
        if (wr) wr_addr <= wr_addr + 1'b1;
        if (rd) rd_addr <= rd_addr + 1'b1;
        if (wr && !rd) count <= count + 1'b1;
        else if (rd && !wr) count <= count - 1'b1;
    end
end

`ifndef SYNTHESIS
always_ff @(posedge aclk) begin
    if (aresetn) begin
        if (wr && full && !rd) $error("xbar_fifo: write while full");
        if (rd && empty) $error("xbar_fifo: read while empty");
    end
end
`endif

endmodule
