`timescale 1ns/1ps

// Convolution engine: im2col + 8x8 Booth systolic array + INT32 accumulation + requantisation.
// Output word address = pixel*og_count + og (same pixel-major / channel-group-minor layout as the input).
module conv_core #(
  parameter int TRUNC_K = 0,
  parameter int ENC_AG  = 0,
  parameter int IN_AW   = 12,   // 64-bit words
  parameter int WGT_AW  = 13,   // 64-bit words
  parameter int OUT_AW  = 12    // 64-bit words
)(
  input  logic              clk,
  input  logic              rst_n,

  input  logic              start,
  input  logic [9:0]        in_w,
  input  logic [9:0]        out_w,
  input  logic [9:0]        out_h,
  input  logic [10:0]       m_total,       // out_w*out_h, <= 1024
  input  logic [7:0]        cing,          // Cin/8
  input  logic [7:0]        og_count,      // Cout/8 handled in this run
  input  logic [2:0]        ksize,         // 1 or 3
  input  logic [1:0]        act_mode,
  input  logic [4:0]        shift,
  input  logic [WGT_AW-1:0] wgt_base,
  input  logic [6:0]        bias_base,
  output logic              busy,
  output logic              done,
  output logic [31:0]       cycles,

  input  logic              in_we,
  input  logic [IN_AW:0]    in_idx,
  input  logic [31:0]       in_wdata,
  input  logic              wgt_we,
  input  logic [WGT_AW:0]   wgt_idx,
  input  logic [31:0]       wgt_wdata,
  input  logic              bias_we,
  input  logic [9:0]        bias_idx,
  input  logic [31:0]       bias_wdata,
  input  logic [OUT_AW:0]   out_ridx,
  output logic [31:0]       out_rdata,

  input  logic              s_in_we,
  input  logic [IN_AW-1:0]  s_in_addr,
  input  logic              s_wgt_we,
  input  logic [WGT_AW-1:0] s_wgt_addr,
  input  logic [63:0]       s_wdata,
  input  logic              s_out_sel,
  input  logic [OUT_AW-1:0] s_out_raddr,
  output logic [63:0]       s_out_rdata,

  input  logic              pool_start,
  input  logic              pool_stride2,
  output logic              pool_busy,
  output logic              pool_done
);
  localparam int ACC_AW = 10;
  localparam int PSUM_W = 20;

  // ---------------------------------------------------------------- control
  logic [WGT_AW-1:0] w_raddr;
  logic              w_load_en;
  logic [2:0]        w_load_row;
  logic [6:0]        bias_raddr;
  logic              bias_cap, im2col_start, blk_start, blk_first, blk_last, blk_done;
  logic [1:0]        blk_ky, blk_kx;
  logic [7:0]        blk_cg, og_cur;

  conv_ctrl #(.WGT_AW(WGT_AW)) u_ctrl (
    .clk, .rst_n, .start, .cing, .og_count, .ksize, .wgt_base, .bias_base, .blk_done,
    .busy, .done, .cycles,
    .w_raddr, .w_load_en, .w_load_row, .bias_raddr, .bias_cap,
    .im2col_start, .blk_start, .blk_ky, .blk_kx, .blk_cg, .blk_first, .blk_last, .og_cur
  );

  // ---------------------------------------------------------------- memories
  logic [IN_AW-1:0] im_addr;
  logic [63:0]      im_rdata;
  ram_hw32_cr64 #(.AW(IN_AW)) u_in_ram (
.clk, .h_we(in_we), .h_idx(in_idx), .h_wdata(in_wdata),
    .s_we(s_in_we), .s_addr(s_in_addr), .s_wdata,
    .c_raddr(im_addr), .c_rdata(im_rdata)
  );

  logic [63:0] w_rdata;
  ram_hw32_cr64 #(.AW(WGT_AW)) u_wgt_ram (
    .clk, .h_we(wgt_we), .h_idx(wgt_idx), .h_wdata(wgt_wdata),
    .s_we(s_wgt_we), .s_addr(s_wgt_addr), .s_wdata,
    .c_raddr(w_raddr), .c_rdata(w_rdata)
  );

  logic [255:0] bias_rd, bias_q;
  for (genvar b = 0; b < 8; b++) begin : g_bias
    simple_dp_ram #(.DW(32), .AW(7)) u_bias (
      .clk, .we(bias_we && (bias_idx[2:0] == b)), .waddr(bias_idx[9:3]), .wdata(bias_wdata),
      .raddr(bias_raddr), .rdata(bias_rd[32*b +: 32])
    );
  end
  always_ff @(posedge clk) if (bias_cap) bias_q <= bias_rd;

  // ---------------------------------------------------------------- im2col + array
  logic        vec_valid;
  logic [63:0] vec_data;

  im2col_gen #(.AW(IN_AW)) u_im2col (
    .clk, .rst_n, .start(im2col_start), .in_w, .out_w, .out_h, .cing,
    .blk_ky, .blk_kx, .blk_cg, .mem_addr(im_addr), .mem_rdata(im_rdata),
    .vec_valid, .vec_data
  );

  logic [8*PSUM_W-1:0] c_vec;
  logic                c_valid;

  systolic_array #(.R(8), .C(8), .TRUNC_K(TRUNC_K), .ENC_AG(ENC_AG), .PSUM_W(PSUM_W)) u_sa (
    .clk, .rst_n,
    .w_load_en, .w_load_row, .w_load_data(w_rdata),
    .a_vec(vec_valid ? vec_data : 64'd0), .a_valid(vec_valid),
    .c_vec, .c_valid
  );

  // ---------------------------------------------------------------- write-back pipeline
  // s0: c_valid, acc read issued | s1: acc data, add | s2: acc write / post-process | s3: output write
  logic [10:0]         wb_m;
  logic                s1_v, s1_last, s2_v, s2_last, s3_v, s3_last, s3_we;
  logic [10:0]         s1_m, s2_m;
  logic [8*PSUM_W-1:0] s1_c;
  logic [255:0]        acc_rdata, sum_comb, s2_sum;
  logic [63:0]         pp_out, s3_data;
  logic [OUT_AW-1:0]   out_ptr, s3_addr;

  wire acc_we = s2_v && !blk_last;

  simple_dp_ram #(.DW(256), .AW(ACC_AW)) u_acc (
    .clk, .we(acc_we), .waddr(s2_m[ACC_AW-1:0]), .wdata(s2_sum),
    .raddr(wb_m[ACC_AW-1:0]), .rdata(acc_rdata)
  );

  always_comb begin
    for (int j = 0; j < 8; j++)
      sum_comb[32*j +: 32] = {{(32-PSUM_W){s1_c[PSUM_W*j + PSUM_W-1]}}, s1_c[PSUM_W*j +: PSUM_W]}
                           + (blk_first ? bias_q[32*j +: 32] : acc_rdata[32*j +: 32]);
  end

  post_process u_pp (.x(s2_sum), .shift, .act_mode, .y(pp_out));

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      wb_m <= '0;
      s1_v <= 1'b0; s2_v <= 1'b0; s3_v <= 1'b0; s3_we <= 1'b0;
    end else begin
      if (blk_start)    wb_m <= '0;
      else if (c_valid) wb_m <= wb_m + 11'd1;

      s1_v <= c_valid;
      s2_v <= s1_v;
      s3_v <= s2_v;
      s3_we <= s2_v && blk_last;
    end
    s1_m    <= wb_m;
    s1_last <= (wb_m == m_total - 11'd1);
    s1_c    <= c_vec;
    s2_m    <= s1_m;
    s2_last <= s1_last;
    s2_sum  <= sum_comb;
    s3_last <= s2_last;
    s3_data <= pp_out;

    if (blk_start) begin
out_ptr <= OUT_AW'(og_cur);
    end else if (s2_v && blk_last) begin
      s3_addr <= out_ptr;
      out_ptr <= out_ptr + OUT_AW'(og_count);
    end
  end

  assign blk_done = s3_v && s3_last;

  // ---------------------------------------------------------------- max-pool (in place on the output RAM)
  logic [OUT_AW-1:0] pool_raddr, pool_waddr;
  logic [63:0]       pool_wdata, out_rd64;
  logic              pool_we;

  maxpool_unit #(.OUT_AW(OUT_AW)) u_pool (
    .clk, .rst_n, .start(pool_start), .stride2(pool_stride2),
    .in_w(out_w), .in_h(out_h), .og_count,
    .busy(pool_busy), .done(pool_done),
    .rd_addr(pool_raddr), .rd_data(out_rd64),
    .wr_en(pool_we), .wr_addr(pool_waddr), .wr_data(pool_wdata)
  );

  ram_cw64_hr32 #(.AW(OUT_AW)) u_out_ram (
    .clk,
    .c_we(s3_we | pool_we),
    .c_waddr(pool_busy ? pool_waddr : s3_addr),
    .c_wdata(pool_busy ? pool_wdata : s3_data),
    .h_ridx(out_ridx), .h_rdata(out_rdata),
    .s_sel(pool_busy | s_out_sel),
    .s_raddr(pool_busy ? pool_raddr : s_out_raddr),
    .s_rdata(out_rd64)
  );
  assign s_out_rdata = out_rd64;
endmodule