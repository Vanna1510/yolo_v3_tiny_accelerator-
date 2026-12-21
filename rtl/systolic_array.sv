`timescale 1ns/1ps

// R x C weight-stationary systolic array: C[m][n] = sum_k A[m][k] * W[k][n]
//   a_vec  : one row of A per cycle, element k in a_vec[8k +: 8]
//   c_vec  : one row of C per cycle, element n in c_vec[PSUM_W*n +: PSUM_W]
// Input skew / output deskew are internal; c_valid trails a_valid by exactly R+C cycles.
// Weights must only be (re)loaded while the array is drained.
module systolic_array #(
  parameter int R       = 8,
  parameter int C       = 8,
  parameter int TRUNC_K = 0,
  parameter int ENC_AG  = 0,
  parameter int PSUM_W  = 20
)(
  input  logic                  clk,
  input  logic                  rst_n,
  input  logic                  w_load_en,
  input  logic [$clog2(R)-1:0]  w_load_row,
  input  logic [C*8-1:0]        w_load_data,
  input  logic [R*8-1:0]        a_vec,
  input  logic                  a_valid,
  output logic [C*PSUM_W-1:0]   c_vec,
  output logic                  c_valid
);
  localparam int LAT = R + C;

  logic signed [7:0]        a_skew   [R];
  logic signed [7:0]        a_wire   [R][C+1];
  logic signed [PSUM_W-1:0] p_wire   [R+1][C];

  // Input skew: row k delayed by k cycles
  for (genvar k = 0; k < R; k++) begin : g_skew
    if (k == 0) begin : g0
      assign a_skew[0] = a_vec[7:0];
    end else begin : gk
      logic signed [7:0] sr [k];
      always_ff @(posedge clk) begin
        sr[0] <= a_vec[8*k +: 8];
        for (int j = 1; j < k; j++) sr[j] <= sr[j-1];
      end
      assign a_skew[k] = sr[k-1];
    end
  end

  for (genvar n = 0; n < C; n++) begin : g_top
    assign p_wire[0][n] = '0;
  end

  for (genvar k = 0; k < R; k++) begin : g_row
    assign a_wire[k][0] = a_skew[k];
    for (genvar n = 0; n < C; n++) begin : g_col
      pe #(.TRUNC_K(TRUNC_K), .ENC_AG(ENC_AG), .PSUM_W(PSUM_W)) u_pe (
        .clk      (clk),
        .w_load   (w_load_en && (w_load_row == k)),
        .w_in     (w_load_data[8*n +: 8]),
        .a_in     (a_wire[k][n]),
        .a_out    (a_wire[k][n+1]),
        .psum_in  (p_wire[k][n]),
        .psum_out (p_wire[k+1][n])
      );
    end
  end

  // Output deskew: column n delayed by C-1-n cycles
  for (genvar n = 0; n < C; n++) begin : g_deskew
    localparam int D = C - 1 - n;
    if (D == 0) begin : g0
      assign c_vec[n*PSUM_W +: PSUM_W] = p_wire[R][n];
    end else begin : gd
      logic signed [PSUM_W-1:0] sr [D];
      always_ff @(posedge clk) begin
        sr[0] <= p_wire[R][n];
        for (int j = 1; j < D; j++) sr[j] <= sr[j-1];
      end
      assign c_vec[n*PSUM_W +: PSUM_W] = sr[D-1];
    end
  end

  logic [LAT-1:0] vpipe;
  always_ff @(posedge clk) begin
    if (!rst_n) vpipe <= '0;
    else        vpipe <= {vpipe[LAT-2:0], a_valid};
  end
  assign c_valid = vpipe[LAT-1];
endmodule