`timescale 1ns/1ps

`ifndef TB_TRUNC_K
  `define TB_TRUNC_K 0
`endif
`ifndef TB_ENC_AG
  `define TB_ENC_AG 0
`endif

// Self-checking test of the whole accelerator: AXI-Lite and AXI-Stream (DMA-style) transfers, conv, max-pool.
// The golden model uses booth_pkg::booth_mul8 with the same TRUNC_K/ENC_AG as the DUT.
module tb_top;
  import booth_pkg::*;

  localparam int TK = `TB_TRUNC_K, AG = `TB_ENC_AG;

  localparam logic [19:0] A_REG = 20'h00000, A_IN = 20'h10000, A_WGT = 20'h20000,
                          A_BIAS = 20'h30000, A_OUT = 20'h40000;

  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;

  logic [19:0] awaddr = 0, araddr = 0;
  logic        awvalid = 0, wvalid = 0, arvalid = 0;
  logic [31:0] wdata = 0;
  logic        bready = 1, rready = 1;
  wire         awready, wready, bvalid, arready, rvalid, irq;
  wire  [31:0] rdata;
  wire  [1:0]  bresp, rresp;

  logic [63:0] s_tdata = 0;
  logic        s_tvalid = 0;
  wire         s_tready;
  wire  [63:0] m_tdata;
  wire         m_tvalid, m_tlast;
  wire  [7:0]  m_tkeep;
  logic        m_tready = 1;

  yolo_conv_accel_top #(.TRUNC_K(TK), .ENC_AG(AG)) dut (
    .s_axi_aclk(clk), .s_axi_aresetn(rst_n),
    .s_axi_awaddr(awaddr), .s_axi_awprot(3'b0), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
    .s_axi_wdata(wdata), .s_axi_wstrb(4'hF), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
    .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
    .s_axi_araddr(araddr), .s_axi_arprot(3'b0), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
    .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
    .s_axis_tdata(s_tdata), .s_axis_tkeep(8'hFF), .s_axis_tlast(1'b0),
    .s_axis_tvalid(s_tvalid), .s_axis_tready(s_tready),
    .m_axis_tdata(m_tdata), .m_axis_tkeep(m_tkeep), .m_axis_tlast(m_tlast),
    .m_axis_tvalid(m_tvalid), .m_axis_tready(m_tready),
    .irq(irq)
  );

  // ------------------------------------------------------------ AXI-Lite master tasks
  task automatic axil_write(input logic [19:0] addr, input logic [31:0] data);
    bit aw_ok, w_ok;
    begin
      awaddr <= addr; awvalid <= 1; wdata <= data; wvalid <= 1;
      aw_ok = 0; w_ok = 0;
      do begin
        @(posedge clk);
        if (awvalid && awready) begin aw_ok = 1; awvalid <= 0; end
        if (wvalid  && wready)  begin w_ok  = 1; wvalid  <= 0; end
      end while (!(aw_ok && w_ok));
      do @(posedge clk); while (!bvalid);
    end
  endtask

  task automatic axil_read(input logic [19:0] addr, output logic [31:0] data);
    begin
      araddr <= addr; arvalid <= 1;
      do @(posedge clk); while (!(arvalid && arready));
      arvalid <= 0;
      do @(posedge clk); while (!rvalid);
      data = rdata;
    end
  endtask

  // ------------------------------------------------------------ AXI-Stream helpers (stand-in for AXI DMA)
  logic [63:0] sbeats [0:4095];
  logic [63:0] rbeats [0:4095];
  int          rcnt = 0;

  always @(posedge clk) begin
if (m_tvalid && m_tready) begin
      rbeats[rcnt] <= m_tdata;
      rcnt         <= rcnt + 1;
    end
  end

  task automatic stream_send(input int target, input int base, input int count);
    begin
      axil_write(A_REG + 20'h30, 32'(target));
      axil_write(A_REG + 20'h34, 32'(base));
      axil_write(A_REG + 20'h38, 32'(count));
      for (int i = 0; i < count; i++) begin
        s_tdata <= sbeats[i]; s_tvalid <= 1;
        do @(posedge clk); while (!s_tready);
      end
      s_tvalid <= 0;
    end
  endtask

  task automatic stream_recv(input int base, input int count);
    begin
      rcnt = 0;
      axil_write(A_REG + 20'h3C, 32'(base));
      axil_write(A_REG + 20'h40, 32'(count));
      while (rcnt < count) @(posedge clk);
    end
  endtask

  // ------------------------------------------------------------ test data
  logic signed [7:0] in_t   [0:4095];
  logic signed [7:0] w_t    [0:16383];
  logic signed [7:0] exp_t  [0:4095];
  logic signed [7:0] pexp_t [0:4095];
  logic [63:0]       outw   [0:4095];
  int                bias_t [0:127];
  int                total_errors = 0;

  function automatic int golden_post(input int acc, input int act, input int sh);
    int v, r;
    begin
      v = acc;
      if (act == 1 && v < 0) v = v >>> 3;
      else if (act == 2 && v < 0) v = 0;
      r = (sh == 0) ? v : ((v + (1 <<< (sh - 1))) >>> sh);
      if (r > 127) r = 127;
      if (r < -128) r = -128;
      return r;
    end
  endfunction

  task automatic read_out(input int nwords, input bit use_stream);
    logic [31:0] lo, hi;
    begin
      if (use_stream) begin
        stream_recv(0, nwords);
        for (int i = 0; i < nwords; i++) outw[i] = rbeats[i];
      end else begin
        for (int i = 0; i < nwords; i++) begin
          axil_read(A_OUT + 20'(i * 8),     lo);
          axil_read(A_OUT + 20'(i * 8 + 4), hi);
          outw[i] = {hi, lo};
        end
      end
    end
  endtask

  task automatic wait_status(input int bitpos);
    logic [31:0] st;
    begin
      st = 0;
      for (int t = 0; t < 200000 && !st[bitpos]; t++) axil_read(A_REG + 20'h04, st);
      if (!st[bitpos]) begin $display("TIMEOUT waiting for status bit %0d", bitpos); total_errors++; end
    end
  endtask

  task automatic run_case(input int K, input int OH, input int OW, input int CIN, input int COUT,
                          input int ACT, input int SH, input int POOL, input bit STREAM);
    int IW, IH, CING, OG, M, RB, acc, errs, widx, PH, PW, sy, sx, cy, cx, mx;
    logic [31:0] w0;
    logic [63:0] word;
    begin
      IW = OW + K - 1; IH = OH + K - 1; CING = CIN / 8; OG = COUT / 8; M = OH * OW; RB = K * K * CING;

      for (int i = 0; i < IH * IW * CIN; i++) in_t[i] = 8'($urandom);
      for (int i = 0; i < COUT * K * K * CIN; i++) w_t[i] = 8'($urandom);
      for (int c = 0; c < COUT; c++) bias_t[c] = int'($urandom_range(0, 40000)) - 20000;

      // golden convolution
      for (int m = 0; m < M; m++) begin
for (int co = 0; co < COUT; co++) begin
          acc = bias_t[co];
          for (int ky = 0; ky < K; ky++)
            for (int kx = 0; kx < K; kx++)
              for (int ci = 0; ci < CIN; ci++)
                acc += booth_mul8(in_t[(((m / OW) + ky) * IW + (m % OW) + kx) * CIN + ci],
                                  w_t[((co * K + ky) * K + kx) * CIN + ci], TK, AG);
          exp_t[m * COUT + co] = golden_post(acc, ACT, SH);
        end
      end

      // golden 2x2 max-pool (Darknet clipping at right/bottom)
      PH = (POOL == 2) ? (OH - 1) / 2 + 1 : OH;
      PW = (POOL == 2) ? (OW - 1) / 2 + 1 : OW;
      if (POOL != 0)
        for (int py = 0; py < PH; py++)
          for (int px = 0; px < PW; px++)
            for (int co = 0; co < COUT; co++) begin
              sy = (POOL == 2) ? py * 2 : py;
              sx = (POOL == 2) ? px * 2 : px;
              mx = -128;
              for (int dy = 0; dy < 2; dy++)
                for (int dx = 0; dx < 2; dx++) begin
                  cy = (sy + dy >= OH) ? sy : sy + dy;
                  cx = (sx + dx >= OW) ? sx : sx + dx;
                  if (exp_t[(cy * OW + cx) * COUT + co] > mx) mx = exp_t[(cy * OW + cx) * COUT + co];
                end
              pexp_t[(py * PW + px) * COUT + co] = mx;
            end

      // ---- load input / weights / bias
      if (STREAM) begin
        for (int w = 0; w < IH * IW * CING; w++) begin
          for (int b = 0; b < 8; b++) sbeats[w][8*b +: 8] = in_t[w * 8 + b];
        end
        stream_send(0, 0, IH * IW * CING);
        for (int og = 0; og < OG; og++)
          for (int ky = 0; ky < K; ky++)
            for (int kx = 0; kx < K; kx++)
              for (int cg = 0; cg < CING; cg++)
                for (int k = 0; k < 8; k++) begin
                  widx = ((og * RB + (ky * K + kx) * CING + cg) * 8 + k);
                  for (int n = 0; n < 8; n++)
                    sbeats[widx][8*n +: 8] = w_t[(((og * 8 + n) * K + ky) * K + kx) * CIN + cg * 8 + k];
                end
        stream_send(1, 0, OG * RB * 8);
        for (int b = 0; b < COUT / 2; b++) sbeats[b] = {32'(bias_t[2*b+1]), 32'(bias_t[2*b])};
        stream_send(2, 0, COUT / 2);
      end else begin
        for (int w = 0; w < IH * IW * CING; w++) begin
          for (int b = 0; b < 8; b++) word[8*b +: 8] = in_t[w * 8 + b];
          axil_write(A_IN + 20'(w * 8),     word[31:0]);
          axil_write(A_IN + 20'(w * 8 + 4), word[63:32]);
        end
        for (int og = 0; og < OG; og++)
          for (int ky = 0; ky < K; ky++)
            for (int kx = 0; kx < K; kx++)
              for (int cg = 0; cg < CING; cg++)
                for (int k = 0; k < 8; k++) begin
                  widx = ((og * RB + (ky * K + kx) * CING + cg) * 8 + k);
                  for (int n = 0; n < 8; n++)
                    word[8*n +: 8] = w_t[(((og * 8 + n) * K + ky) * K + kx) * CIN + cg * 8 + k];
                  axil_write(A_WGT + 20'(widx * 8),     word[31:0]);
axil_write(A_WGT + 20'(widx * 8 + 4), word[63:32]);
                end
        for (int c = 0; c < COUT; c++) axil_write(A_BIAS + 20'(c * 4), 32'(bias_t[c]));
      end

      // ---- run convolution
      axil_write(A_REG + 20'h08, 32'(IW));
      axil_write(A_REG + 20'h0C, 32'(OW) | (32'(OH) << 16));
      axil_write(A_REG + 20'h10, 32'(CING) | (32'(OG) << 16));
      axil_write(A_REG + 20'h14, 32'(K) | (32'(ACT) << 4) | (32'(SH) << 8));
      axil_write(A_REG + 20'h18, 32'(M));
      axil_write(A_REG + 20'h1C, 32'd0);
      axil_write(A_REG + 20'h20, 32'd0);
      axil_write(A_REG + 20'h00, 32'd1);
      wait_status(1);
      axil_read(A_REG + 20'h24, w0);

      read_out(M * OG, STREAM);
      errs = 0;
      for (int m = 0; m < M; m++)
        for (int og = 0; og < OG; og++)
          for (int n = 0; n < 8; n++)
            if ($signed(outw[m * OG + og][8*n +: 8]) !== exp_t[m * COUT + og * 8 + n]) begin
              errs++;
              if (errs < 8) $display("  CONV MISMATCH m=%0d ch=%0d got=%0d exp=%0d", m, og * 8 + n,
                                     $signed(outw[m * OG + og][8*n +: 8]), exp_t[m * COUT + og * 8 + n]);
            end
      $display("conv K=%0d out=%0dx%0d Cin=%0d Cout=%0d act=%0d shift=%0d %s : %s (%0d cycles)",
               K, OW, OH, CIN, COUT, ACT, SH, STREAM ? "[stream]" : "[lite]", errs == 0 ? "PASS" : "FAIL", w0);
      total_errors += errs;

      // ---- max-pool in place
      if (POOL != 0) begin
        axil_write(A_REG + 20'h48, 32'd1 | ((POOL == 2) ? 32'd2 : 32'd0));
        wait_status(3);
        read_out(PH * PW * OG, STREAM);
        errs = 0;
        for (int p = 0; p < PH * PW; p++)
          for (int og = 0; og < OG; og++)
            for (int n = 0; n < 8; n++)
              if ($signed(outw[p * OG + og][8*n +: 8]) !== pexp_t[p * COUT + og * 8 + n]) begin
                errs++;
                if (errs < 8) $display("  POOL MISMATCH p=%0d ch=%0d got=%0d exp=%0d", p, og * 8 + n,
                                       $signed(outw[p * OG + og][8*n +: 8]), pexp_t[p * COUT + og * 8 + n]);
              end
        $display("pool stride%0d %0dx%0d -> %0dx%0d : %s", POOL, OW, OH, PW, PH, errs == 0 ? "PASS" : "FAIL");
        total_errors += errs;
      end
    end
  endtask

  initial begin
    logic [31:0] id;
    repeat (5) @(posedge clk);
    rst_n = 1;
    repeat (2) @(posedge clk);

    axil_read(A_REG + 20'h28, id);
    $display("ID=%h", id);

    run_case(3, 4, 4, 16, 16, 1, 11, 0, 0);
    run_case(1, 5, 7, 24,  8, 0,  9, 0, 1);
    run_case(3, 3, 5,  8, 24, 2, 10, 0, 0);
    run_case(3, 6, 6, 32, 16, 1, 12, 2, 1);
    run_case(3, 5, 5, 16,  8, 1, 11, 2, 0);
    run_case(3, 6, 6,  8, 16, 1, 10, 1, 1);

    if (total_errors == 0) $display("TB_TOP PASS (TRUNC_K=%0d ENC_AG=%0d)", TK, AG);
    else                   $display("TB_TOP FAIL errors=%0d", total_errors);
    $finish;
  end

  initial begin
    #400_000_000;
    $display("TB_TOP WATCHDOG TIMEOUT");
    $finish;
  end
endmodule