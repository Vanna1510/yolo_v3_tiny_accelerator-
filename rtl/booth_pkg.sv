`timescale 1ns/1ps

// Approximate radix-4 Booth multiplier model (signed 8x8 -> 16).
//   trunc_k : partial-product bits below column k are dropped (+ mean-error compensation)
//   enc_ag  : Booth groups 0..enc_ag-1 use a simplified encoder without the 2x selection
//             (digit +/-2 is replaced by +/-1, error <= |x|*4^i per group, no shifter needed)
// trunc_k = 0 and enc_ag = 0 gives the exact product.
package booth_pkg;

  function automatic logic signed [15:0] booth_mul8(
    input logic signed [7:0] x,
    input logic signed [7:0] y,
    input int                trunc_k,
    input int                enc_ag
  );
    logic signed [15:0] xe, pp, acc;
    logic        [15:0] keep;
    logic        [8:0]  ypad;
    logic        [2:0]  g;
    int                 comp;
    begin
      xe   = {{8{x[7]}}, x};
      ypad = {y, 1'b0};
      acc  = 16'sd0;
      comp = 0;
      keep = ~((16'd1 << trunc_k) - 16'd1);
      for (int i = 0; i < 4; i++) begin
        g = ypad[2*i +: 3];
        case (g)
          3'b001, 3'b010: pp = xe;
          3'b011:         pp = (i < enc_ag) ? xe : (xe <<< 1);
          3'b100:         pp = (i < enc_ag) ? -xe : -(xe <<< 1);
          3'b101, 3'b110: pp = -xe;
          default:        pp = 16'sd0;
        endcase
        pp  = pp <<< (2*i);
        pp  = pp & keep;
        acc = acc + pp;
        // mean value of the dropped columns, only when something was actually dropped (digit and x non-zero)
        if (trunc_k > 2*i && g != 3'b000 && g != 3'b111 && x != 8'sd0)
          comp += ((1 << trunc_k) - (1 << (2*i))) >> 1;
      end
      if (trunc_k > 0) acc = acc + 16'(comp);
      booth_mul8 = acc;
    end
  endfunction

endpackage
