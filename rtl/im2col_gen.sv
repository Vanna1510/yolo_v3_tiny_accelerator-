`timescale 1ns/1ps

// im2col address generator for one reduction block (ky, kx, channel group cg).
// Input buffer layout: word address = (y*in_w + x)*cing + cg, one 64-bit word = 8 channels.
// For every output pixel (raster order) it fetches the 8-channel word at (oy+ky, ox+kx) and
// emits it as one im2col column slice. Padding is done by software, so the window is always in range.
// Latency: start -> first vec_valid = 5 cycles; then one vector per cycle for out_w*out_h cycles.
module im2col_gen #(
  parameter int AW = 12
)(
  input  logic          clk,
  input  logic          rst_n,
  input  logic          start,
  input  logic [9:0]    in_w,
  input  logic [9:0]    out_w,
  input  logic [9:0]    out_h,
  input  logic [7:0]    cing,
  input  logic [1:0]    blk_ky,
  input  logic [1:0]    blk_kx,
  input  logic [7:0]    blk_cg,
  output logic [AW-1:0] mem_addr,
  input  logic [63:0]   mem_rdata,
  output logic          vec_valid,
  output logic [63:0]   vec_data
);
  typedef enum logic [1:0] {S_IDLE, S_INIT0, S_INIT1, S_RUN} state_t;
  state_t state;

  logic [15:0] t1, row_stride, row_base, cur;
  logic [9:0]  ox, oy;
  logic        rd_v;

  wire last_px = (ox == out_w - 10'd1) && (oy == out_h - 10'd1);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state <= S_IDLE;
      rd_v  <= 1'b0;
    end else begin
      rd_v <= 1'b0;
      case (state)
        S_IDLE: if (start) state <= S_INIT0;

        S_INIT0: begin
          t1         <= blk_ky * in_w + blk_kx;
          row_stride <= in_w * cing;
          state      <= S_INIT1;
        end

        S_INIT1: begin
          row_base <= t1 * cing + blk_cg;
          cur      <= t1 * cing + blk_cg;
          ox       <= '0;
          oy       <= '0;
          state    <= S_RUN;
        end

        S_RUN: begin
          mem_addr <= cur[AW-1:0];
          rd_v     <= 1'b1;
          if (last_px) begin
            state <= S_IDLE;
          end else if (ox == out_w - 10'd1) begin
            ox       <= '0;
            oy       <= oy + 10'd1;
            row_base <= row_base + row_stride;
            cur      <= row_base + row_stride;
          end else begin
            ox  <= ox + 10'd1;
            cur <= cur + cing;
          end
        end

        default: state <= S_IDLE;
      endcase
    end
  end

  // mem_addr registered at t+1, BRAM data at t+2
  always_ff @(posedge clk) begin
    if (!rst_n) vec_valid <= 1'b0;
    else        vec_valid <= rd_v;
  end
  assign vec_data = mem_rdata;
endmodule
