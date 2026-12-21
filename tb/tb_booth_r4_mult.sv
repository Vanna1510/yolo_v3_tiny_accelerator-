`timescale 1ns/1ps

// Exhaustive check of the Booth multiplier: exact config must equal x*y; approximate configs report error stats.
module tb_booth_r4_mult;
  import booth_pkg::*;

  logic signed [7:0]  x, y;
  logic signed [15:0] p_exact, p_a1, p_a2, p_a3;

  booth_r4_mult #(.TRUNC_K(0), .ENC_AG(0)) u_exact (.x, .y, .p(p_exact));
  booth_r4_mult #(.TRUNC_K(4), .ENC_AG(0)) u_t4    (.x, .y, .p(p_a1));
  booth_r4_mult #(.TRUNC_K(0), .ENC_AG(2)) u_e2    (.x, .y, .p(p_a2));
  booth_r4_mult #(.TRUNC_K(4), .ENC_AG(1)) u_t4e1  (.x, .y, .p(p_a3));

  longint unsigned sum_abs [4];
  longint          sum_err [4];
  int              max_abs [4];
  int              errors;

  task automatic acc_stat(input int idx, input int e);
    sum_abs[idx] += (e < 0) ? -e : e;
    sum_err[idx] += e;
    if (((e < 0) ? -e : e) > max_abs[idx]) max_abs[idx] = (e < 0) ? -e : e;
  endtask

  initial begin
    errors = 0;
    for (int i = 0; i < 4; i++) begin sum_abs[i] = 0; sum_err[i] = 0; max_abs[i] = 0; end

    for (int xi = -128; xi < 128; xi++) begin
      for (int yi = -128; yi < 128; yi++) begin
        x = xi; y = yi;
        #1;
        if (p_exact !== 16'(xi * yi)) begin
          errors++;
          if (errors < 10) $display("EXACT MISMATCH x=%0d y=%0d got=%0d exp=%0d", xi, yi, p_exact, xi*yi);
        end
        if (p_a1 !== booth_mul8(x, y, 4, 0)) errors++;
        if (p_a2 !== booth_mul8(x, y, 0, 2)) errors++;
        if (p_a3 !== booth_mul8(x, y, 4, 1)) errors++;
        acc_stat(0, p_a1 - xi*yi);
        acc_stat(1, p_a2 - xi*yi);
        acc_stat(2, p_a3 - xi*yi);
      end
    end

    $display("config          MED      bias     maxAE");
    $display("trunc4        %8.3f %8.3f %6d", real'(sum_abs[0])/65536.0, real'(sum_err[0])/65536.0, max_abs[0]);
    $display("enc_ag2       %8.3f %8.3f %6d", real'(sum_abs[1])/65536.0, real'(sum_err[1])/65536.0, max_abs[1]);
    $display("trunc4+enc1   %8.3f %8.3f %6d", real'(sum_abs[2])/65536.0, real'(sum_err[2])/65536.0, max_abs[2]);

    if (errors == 0) $display("TB_BOOTH PASS");
    else             $display("TB_BOOTH FAIL errors=%0d", errors);
    $finish;
  end
endmodule