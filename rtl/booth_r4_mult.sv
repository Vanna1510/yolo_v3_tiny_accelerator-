`timescale 1ns/1ps

// LUT-based (no DSP) approximate radix-4 Booth multiplier, signed 8x8 -> 16.
// x = multiplicand (activation), y = Booth-recoded multiplier (stationary weight).
(* use_dsp = "no" *)
module booth_r4_mult #(
  parameter int TRUNC_K = 0,
  parameter int ENC_AG  = 0
)(
  input  logic signed [7:0]  x,
  input  logic signed [7:0]  y,
  output logic signed [15:0] p
);
  import booth_pkg::*;

  always_comb p = booth_mul8(x, y, TRUNC_K, ENC_AG);
endmodule