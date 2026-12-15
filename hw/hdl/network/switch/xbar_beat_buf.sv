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
 * @brief   Beat RAM with a streaming read-ahead, the storage of the crossbar's queues
 *
 * The owner writes beats at addresses of its choice (wr_ptr), so it can roll a frame back, and
 * tells the buffer up to which pointer the data is final (rd_limit). The buffer reads everything
 * up to rd_limit, in order, into a small FIFO, so the head beat is available without the RAM's
 * read latency and the queue can deliver one beat per cycle without gaps.
 *
 * Pointers have one bit more than the address, so full and empty can be told apart. A RAM entry
 * is free as soon as it has been read into the read-ahead FIFO (rd_ptr).
 *
 * RAM read latency is 2 (registered read + output register), which maps to block RAM with its
 * output register. PF_DEPTH = 4 keeps one beat per cycle; larger values add slack.
 */
module xbar_beat_buf #(
    parameter integer WIDTH    = 513,
    parameter integer DEPTH    = 512,   // power of 2
    parameter integer PF_DEPTH = 4,     // power of 2, at least 4
    parameter integer PTR_BITS = $clog2(DEPTH) + 1
) (
    input  logic                    aclk,
    input  logic                    aresetn,

    // Write port
    input  logic                    wr_en,
    input  logic [PTR_BITS-1:0]     wr_ptr,
    input  logic [WIDTH-1:0]        wr_data,

    // Beats before rd_limit are final and may be read
    input  logic [PTR_BITS-1:0]     rd_limit,

    // Beats before rd_ptr have left the RAM; their entries are free
    output logic [PTR_BITS-1:0]     rd_ptr,

    // Head of the read-ahead FIFO
    output logic                    head_valid,
    output logic [WIDTH-1:0]        head_data,
    input  logic                    pop
);

localparam integer ADDR_BITS = $clog2(DEPTH);
localparam integer PF_BITS = $clog2(PF_DEPTH);

// RAM
(* ram_style = "block" *) logic [WIDTH-1:0] mem [DEPTH];
logic [WIDTH-1:0] rd_q1, rd_q2;
logic rd_v1, rd_v2;
logic rd_issue;

// Read-ahead FIFO
logic [PF_BITS:0] pf_count;
logic pf_empty;

// Read when there is final data and room for it in the FIFO, counting the reads still in the RAM pipeline
assign rd_issue = (rd_ptr != rd_limit) &&
                  ({1'b0, pf_count} + (PF_BITS+2)'(rd_v1) + (PF_BITS+2)'(rd_v2) < (PF_BITS+2)'(PF_DEPTH));

always_ff @(posedge aclk) begin
    if (wr_en) mem[wr_ptr[ADDR_BITS-1:0]] <= wr_data;
    if (rd_issue) rd_q1 <= mem[rd_ptr[ADDR_BITS-1:0]];
    rd_q2 <= rd_q1;
end

always_ff @(posedge aclk) begin
    if (aresetn == 1'b0) begin
        rd_ptr <= '0;
        rd_v1 <= 1'b0;
        rd_v2 <= 1'b0;
    end
    else begin
        if (rd_issue) rd_ptr <= rd_ptr + 1'b1;
        rd_v1 <= rd_issue;
        rd_v2 <= rd_v1;
    end
end

xbar_fifo #(
    .WIDTH(WIDTH),
    .DEPTH(PF_DEPTH)
) inst_pf (
    .aclk(aclk),
    .aresetn(aresetn),
    .wr(rd_v2),
    .wr_data(rd_q2),
    .rd(pop),
    .rd_data(head_data),
    .count(pf_count),
    .empty(pf_empty),
    .full()
);

assign head_valid = !pf_empty;

endmodule
