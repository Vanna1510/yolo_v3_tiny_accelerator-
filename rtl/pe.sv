`timescale 1ns/1ps

// Weight-stationary processing element.
// Timing: activation a_in at cycle t -> a_out at t+1, psum_out (psum_in + a_in*w) at t+2.
module pe #(
  parameter int TRUNC_K = 0,
  parameter int ENC_AG  = 0,
  parameter int PSUM_W  = 20
)(
  input  logic                      clk,
  input  logic                      w_load,
  input  logic signed [7:0]         w_in,
  input  logic signed [7:0]         a_in,
  output logic signed [7:0]         a_out,
  input  logic signed [PSUM_W-1:0]  psum_in,
  output logic signed [PSUM_W-1:0]  psum_out
);
  logic signed [7:0]  w_q;
  logic signed [15:0] prod, prod_q;

  booth_r4_mult #(.TRUNC_K(TRUNC_K), .ENC_AG(ENC_AG)) u_mul (
    .x(a_in), .y(w_q), .p(prod)
  );

  always_ff @(posedge clk) begin
    if (w_load) w_q <= w_in;
    a_out    <= a_in;
    prod_q   <= prod;
    psum_out <= psum_in + PSUM_W'(prod_q);
  end
endmodule