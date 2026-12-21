`timescale 1ns/1ps

`ifndef TB_TRUNC_K
  `define TB_TRUNC_K 0
`endif
`ifndef TB_ENC_AG
  `define TB_ENC_AG 0
`endif

// Random matrix multiply through the 8x8 array; checks results and the R+C latency.
module tb_systolic_array;
  import booth_pkg::*;

  localparam int R = 8, C = 8, PSUM_W = 20, NV = 40;
  localparam int TK = `TB_TRUNC_K, AG = `TB_ENC_AG;

  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;

  logic                 w_load_en = 0;
  logic [2:0]           w_load_row = 0;
  logic [C*8-1:0]       w_load_data = 0;
  logic [R*8-1:0]       a_vec = 0;
  logic                 a_valid = 0;
  logic [C*PSUM_W-1:0]  c_vec;
  logic                 c_valid;

  systolic_array #(.R(R), .C(C), .TRUNC_K(TK), .ENC_AG(AG), .PSUM_W(PSUM_W)) dut (
    .clk, .rst_n, .w_load_en, .w_load_row, .w_load_data, .a_vec, .a_valid, .c_vec, .c_valid
  );

  logic signed [7:0] wmat [R][C];
  logic signed [7:0] amat [NV][R];
  int errors = 0, in_cnt = 0, out_cnt = 0, first_out_cycle = -1, cycle = 0, exp_v;

  always @(posedge clk) cycle <= cycle + 1;

  // checker
  always @(posedge clk) begin
    if (c_valid) begin
      if (first_out_cycle < 0) first_out_cycle <= cycle;
      for (int n = 0; n < C; n++) begin
        exp_v = 0;
        for (int k = 0; k < R; k++) exp_v += booth_mul8(amat[out_cnt][k], wmat[k][n], TK, AG);
        if ($signed(c_vec[n*PSUM_W +: PSUM_W]) !== exp_v) begin
          errors++;
          if (errors < 10) $display("MISMATCH m=%0d n=%0d got=%0d exp=%0d", out_cnt, n,
                                    $signed(c_vec[n*PSUM_W +: PSUM_W]), exp_v);
        end
      end
      out_cnt++;
    end
  end

  initial begin
    repeat (4) @(posedge clk);
    rst_n = 1;

    for (int k = 0; k < R; k++) for (int n = 0; n < C; n++) wmat[k][n] = 8'($urandom);
    for (int m = 0; m < NV; m++) for (int k = 0; k < R; k++) amat[m][k] = 8'($urandom);

    // load weights row by row
    for (int k = 0; k < R; k++) begin
      @(posedge clk);
      w_load_en <= 1; w_load_row <= k[2:0];
      for (int n = 0; n < C; n++) w_load_data[8*n +: 8] <= wmat[k][n];
    end
    @(posedge clk);
    w_load_en <= 0;

    // stream NV vectors back to back
    for (int m = 0; m < NV; m++) begin
      @(posedge clk);
      a_valid <= 1;
      for (int k = 0; k < R; k++) a_vec[8*k +: 8] <= amat[m][k];
      if (m == 0) in_cnt = cycle + 1;
    end
    @(posedge clk);
    a_valid <= 0;
    a_vec   <= '0;

    repeat (R + C + 10) @(posedge clk);

    if (out_cnt != NV) begin errors++; $display("expected %0d outputs, got %0d", NV, out_cnt); end
    if (first_out_cycle - in_cnt != R + C) begin
      errors++;
      $display("latency %0d, expected %0d", first_out_cycle - in_cnt, R + C);
    end
    if (errors == 0) $display("TB_SYSTOLIC PASS (TRUNC_K=%0d ENC_AG=%0d)", TK, AG);
    else             $display("TB_SYSTOLIC FAIL errors=%0d", errors);
    $finish;
  end
endmodule