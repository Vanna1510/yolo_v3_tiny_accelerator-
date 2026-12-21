`timescale 1ns/1ps

// In-place 2x2 max-pool (stride 1 or 2, Darknet edge semantics: windows clipped at the right/bottom)
// over the conv output tile held in the output RAM (word address = pixel*og_count + og).
// The pooled tile is written back to the same RAM at the same layout, in raster order. Every
// destination word index is <= the first source word of its window, so no unread data is overwritten.
module maxpool_unit #(
  parameter int OUT_AW = 12
)(
  input  logic              clk,
  input  logic              rst_n,
  input  logic              start,
  input  logic              stride2,
  input  logic [9:0]        in_w,
  input  logic [9:0]        in_h,
  input  logic [7:0]        og_count,
  output logic              busy,
  output logic              done,
  output logic [OUT_AW-1:0] rd_addr,   // registered; read data returns one cycle later
  input  logic [63:0]       rd_data,
  output logic              wr_en,
  output logic [OUT_AW-1:0] wr_addr,
  output logic [63:0]       wr_data
);
  wire [9:0] wo = stride2 ? ((in_w - 10'd1) >> 1) + 10'd1 : in_w;
  wire [9:0] ho = stride2 ? ((in_h - 10'd1) >> 1) + 10'd1 : in_h;

  logic       run;
  logic [9:0] oy, ox;
  logic [7:0] g;
  logic [1:0] q;

  wire last0 = (q == 2'd3) && (g == og_count - 8'd1) && (ox == wo - 10'd1) && (oy == ho - 10'd1);

  wire [9:0]  sy     = stride2 ? {oy[8:0], 1'b0} : oy;
  wire [9:0]  sx     = stride2 ? {ox[8:0], 1'b0} : ox;
  wire [10:0] cy_raw = {1'b0, sy} + {10'd0, q[1]};
  wire [10:0] cx_raw = {1'b0, sx} + {10'd0, q[0]};
  wire [9:0]  cy     = (cy_raw >= {1'b0, in_h}) ? sy : cy_raw[9:0];
  wire [9:0]  cx     = (cx_raw >= {1'b0, in_w}) ? sx : cx_raw[9:0];

  logic        v1, v2, v3, v4, l1, l2, l3, l4, lw;
  logic [1:0]  q1, q2, q3, q4;
  logic [7:0]  g1, g2;
  logic [9:0]  cy1, cx1;
  logic [19:0] pix2;
  logic [63:0] acc;
  logic [OUT_AW-1:0] wcnt;

  function automatic logic [63:0] max8(input logic [63:0] a, input logic [63:0] b);
    logic [63:0] r;
    for (int j = 0; j < 8; j++)
      r[8*j +: 8] = ($signed(a[8*j +: 8]) > $signed(b[8*j +: 8])) ? a[8*j +: 8] : b[8*j +: 8];
    return r;
  endfunction

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      run <= 1'b0; busy <= 1'b0; done <= 1'b0; wr_en <= 1'b0;
      v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; v4 <= 1'b0; lw <= 1'b0;
    end else begin
      done  <= 1'b0;
      wr_en <= 1'b0;

      // stage 0: window-corner counters
      if (start && !busy) begin
        run <= 1'b1; busy <= 1'b1;
        oy <= '0; ox <= '0; g <= '0; q <= '0; wcnt <= '0;
      end else if (run) begin
        q <= q + 2'd1;
        if (q == 2'd3) begin
          g <= g + 8'd1;
          if (g == og_count - 8'd1) begin
            g <= '0;
            if (ox == wo - 10'd1) begin ox <= '0; oy <= oy + 10'd1; end
            else                  ox <= ox + 10'd1;
          end
        end
        if (last0) run <= 1'b0;
      end

      // stage 1..3: address pipeline
v1 <= run;  l1 <= last0; q1 <= q;  g1 <= g;  cy1 <= cy; cx1 <= cx;
      v2 <= v1;   l2 <= l1;    q2 <= q1; g2 <= g1;  pix2 <= cy1 * in_w + cx1;
      v3 <= v2;   l3 <= l2;    q3 <= q2;            rd_addr <= pix2[OUT_AW-1:0] * og_count + g2;
      v4 <= v3;   l4 <= l3;    q4 <= q3;

      // stage 4: reduce 4 words, write on the 4th
      lw <= v4 && l4 && (q4 == 2'd3);
      if (v4) begin
        if (q4 == 2'd0)      acc <= rd_data;
        else if (q4 != 2'd3) acc <= max8(acc, rd_data);
        else begin
          wr_en   <= 1'b1;
          wr_data <= max8(acc, rd_data);
          wr_addr <= wcnt;
          wcnt    <= wcnt + 1'b1;
        end
      end

      if (wr_en && lw) begin
        done <= 1'b1;
        busy <= 1'b0;
      end
    end
  end
endmodule