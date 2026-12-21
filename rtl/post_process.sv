`timescale 1ns/1ps

// Post-processing for 8 output channels: activation -> rounding right shift -> int8 saturation.
//   act_mode: 0 linear, 1 leaky (x<0 -> x>>>3), 2 ReLU
module post_process (
  input  logic [255:0] x,
  input  logic [4:0]   shift,
  input  logic [1:0]   act_mode,
  output logic [63:0]  y
);
  logic signed [31:0] v, r;

  always_comb begin
    y = '0;
    for (int j = 0; j < 8; j++) begin
      v = $signed(x[32*j +: 32]);
      if (act_mode == 2'd1 && v < 0)      v = v >>> 3;
      else if (act_mode == 2'd2 && v < 0) v = 32'sd0;
      r = (shift == 5'd0) ? v : ((v + (32'sd1 <<< (shift - 5'd1))) >>> shift);
      if (r > 127)       y[8*j +: 8] = 8'h7F;
      else if (r < -128) y[8*j +: 8] = 8'h80;
      else               y[8*j +: 8] = r[7:0];
    end
  end
endmodule