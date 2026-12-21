`timescale 1ns/1ps

// Layer sequencer: for each group of 8 output channels (og) and each reduction block
// (ky,kx,cg): load 8x8 weights into the array, stream M im2col vectors, wait for write-back.
// Weights are stored in block order, so the weight read pointer just increments.
module conv_ctrl #(
  parameter int WGT_AW = 13
)(
  input  logic              clk,
  input  logic              rst_n,
  input  logic              start,
  input  logic [7:0]        cing,
  input  logic [7:0]        og_count,
  input  logic [2:0]        ksize,
  input  logic [WGT_AW-1:0] wgt_base,
  input  logic [6:0]        bias_base,
  input  logic              blk_done,

  output logic              busy,
  output logic              done,
  output logic [31:0]       cycles,

  output logic [WGT_AW-1:0] w_raddr,
  output logic              w_load_en,
  output logic [2:0]        w_load_row,
  output logic [6:0]        bias_raddr,
  output logic              bias_cap,
  output logic              im2col_start,
  output logic              blk_start,
  output logic [1:0]        blk_ky,
  output logic [1:0]        blk_kx,
  output logic [7:0]        blk_cg,
  output logic              blk_first,
  output logic              blk_last,
  output logic [7:0]        og_cur
);
  typedef enum logic [2:0] {S_IDLE, S_BIAS_RD, S_BIAS_CAP, S_WL, S_START, S_WAIT, S_NEXT, S_DONE} state_t;
  state_t state;

  logic [WGT_AW-1:0] wptr;
  logic [3:0]        wl_cnt;
  logic [7:0]        og;

  assign w_raddr      = wptr;
  assign og_cur       = og;
  assign bias_raddr   = bias_base + og[6:0];
  assign bias_cap     = (state == S_BIAS_CAP);
  assign im2col_start = (state == S_START);
  assign blk_start    = (state == S_START);
  assign done         = (state == S_DONE);
  assign busy         = (state != S_IDLE);
  assign blk_first    = (blk_ky == 2'd0) && (blk_kx == 2'd0) && (blk_cg == 8'd0);
  assign blk_last     = (blk_cg == cing - 8'd1) && (blk_kx == ksize[1:0] - 2'd1) && (blk_ky == ksize[1:0] - 2'd1);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      state     <= S_IDLE;
      w_load_en <= 1'b0;
      cycles    <= '0;
    end else begin
      w_load_en  <= (state == S_WL) && (wl_cnt < 4'd8);
      w_load_row <= wl_cnt[2:0];

      if (start) cycles <= '0;
      else if (busy) cycles <= cycles + 32'd1;

      case (state)
        S_IDLE: if (start) begin
          og     <= '0;
          blk_ky <= '0;
          blk_kx <= '0;
          blk_cg <= '0;
          wptr   <= wgt_base;
          wl_cnt <= '0;
          state  <= S_BIAS_RD;
        end

        S_BIAS_RD:  state <= S_BIAS_CAP;
        S_BIAS_CAP: state <= S_WL;

        S_WL: begin
          if (wl_cnt < 4'd8) wptr <= wptr + 1'b1;
          wl_cnt <= wl_cnt + 4'd1;
          if (wl_cnt == 4'd8) state <= S_START;
        end

        S_START: state <= S_WAIT;

        S_WAIT: if (blk_done) state <= S_NEXT;

        S_NEXT: begin
          wl_cnt <= '0;
          if (!blk_last) begin
if (blk_cg != cing - 8'd1) begin
              blk_cg <= blk_cg + 8'd1;
            end else begin
              blk_cg <= '0;
              if (blk_kx != ksize[1:0] - 2'd1) begin
                blk_kx <= blk_kx + 2'd1;
              end else begin
                blk_kx <= '0;
                blk_ky <= blk_ky + 2'd1;
              end
            end
            state <= S_WL;
          end else begin
            blk_cg <= '0;
            blk_kx <= '0;
            blk_ky <= '0;
            if (og == og_count - 8'd1) begin
              state <= S_DONE;
            end else begin
              og    <= og + 8'd1;
              state <= S_BIAS_RD;
            end
          end
        end

        S_DONE: state <= S_IDLE;

        default: state <= S_IDLE;
      endcase
    end
  end
endmodule