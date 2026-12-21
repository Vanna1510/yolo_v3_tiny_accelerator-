`timescale 1ns/1ps

// AXI4-Lite wrapper around conv_core. Address map (byte offsets, 1 MiB window):
//   0x00000 CTRL      W: bit0 start, bit1 clear done
//   0x00004 STATUS    R: bit0 busy, bit1 done (sticky)
//   0x00008 CFG_IN    in_w[9:0]
//   0x0000C CFG_OUT   out_w[9:0], out_h[25:16]
//   0x00010 CFG_CH    cing[7:0] (=Cin/8), og_count[23:16] (=Cout/8 in this run)
//   0x00014 CFG_MODE  ksize[2:0], act[5:4] (0 lin, 1 leaky 1/8, 2 relu), shift[12:8]
//   0x00018 M_TOTAL   out_w*out_h (<=1024)
//   0x0001C WGT_BASE  weight-buffer start (64-bit word index)
//   0x00020 BIAS_BASE bias start (group-of-8 index)
//   0x00024 CYCLES    R: cycles of last run
//   0x00028 ID        R
//   0x0002C HWCFG     R: {ENC_AG[15:8], TRUNC_K[7:0]}
//   0x00030 SIN_CFG   stream-in target: 0 input buf, 1 weight buf, 2 bias buf
//   0x00034 SIN_BASE  start address (64-bit word index; bias: first channel)
//   0x00038 SIN_COUNT W: number of 64-bit beats, arms the receiver (then start AXI DMA MM2S)
//   0x0003C SOUT_BASE output-buffer start word
//   0x00040 SOUT_COUNT W: number of 64-bit words, starts the transmitter (S2MM DMA; TLAST on last beat)
//   0x00044 DMA_STATUS R: bit0 sin_busy, bit1 sin_done, bit2 sout_busy, bit3 sout_done (sticky done)
//   0x00048 POOL_CTRL W: bit0 start, bit1 stride2. In-place 2x2 max-pool of the conv tile
//                     (out_w x out_h x og_count in CFG_OUT/CFG_CH); STATUS bit2 busy, bit3 done
//   0x10000 input buffer  (W, 32-bit words, 8 B = 8 channels of one pixel, addr=(y*in_w+x)*cing+cg)
//   0x20000 weight buffer (W, 8 B per array row, see README)
//   0x30000 bias buffer   (W, int32 per output channel)
//   0x40000 output buffer (R, 8 B = 8 channels, addr=pixel*og_count+og)
// Configuration registers and buffers must not be touched while STATUS.busy = 1.
module yolo_conv_accel_top #(
  parameter int TRUNC_K = 3,
  parameter int ENC_AG  = 0,
  parameter int IN_AW   = 12,
  parameter int WGT_AW  = 13,
  parameter int OUT_AW  = 12
)(
  (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 s_axi_aclk CLK" *)
  (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi:s_axis:m_axis, ASSOCIATED_RESET s_axi_aresetn" *)
  input  logic        s_axi_aclk,
  (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 s_axi_aresetn RST" *)
  (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
  input  logic        s_axi_aresetn,

  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi AWADDR" *)  input  logic [19:0] s_axi_awaddr,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi AWPROT" *)  input  logic [2:0]  s_axi_awprot,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi AWVALID" *) input  logic        s_axi_awvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi AWREADY" *) output logic        s_axi_awready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi WDATA" *)   input  logic [31:0] s_axi_wdata,
(* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi WSTRB" *)   input  logic [3:0]  s_axi_wstrb,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi WVALID" *)  input  logic        s_axi_wvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi WREADY" *)  output logic        s_axi_wready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi BRESP" *)   output logic [1:0]  s_axi_bresp,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi BVALID" *)  output logic        s_axi_bvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi BREADY" *)  input  logic        s_axi_bready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi ARADDR" *)  input  logic [19:0] s_axi_araddr,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi ARPROT" *)  input  logic [2:0]  s_axi_arprot,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi ARVALID" *) input  logic        s_axi_arvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi ARREADY" *) output logic        s_axi_arready,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi RDATA" *)   output logic [31:0] s_axi_rdata,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi RRESP" *)   output logic [1:0]  s_axi_rresp,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi RVALID" *)  output logic        s_axi_rvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi RREADY" *)  input  logic        s_axi_rready,

  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TDATA" *)  input  logic [63:0] s_axis_tdata,
  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TKEEP" *)  input  logic [7:0]  s_axis_tkeep,
  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TLAST" *)  input  logic        s_axis_tlast,
  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TVALID" *) input  logic        s_axis_tvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TREADY" *) output logic        s_axis_tready,

  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TDATA" *)  output logic [63:0] m_axis_tdata,
  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TKEEP" *)  output logic [7:0]  m_axis_tkeep,
  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TLAST" *)  output logic        m_axis_tlast,
  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TVALID" *) output logic        m_axis_tvalid,
  (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TREADY" *) input  logic        m_axis_tready,

  (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 irq INTERRUPT" *)
  (* X_INTERFACE_PARAMETER = "SENSITIVITY LEVEL_HIGH" *)
  output logic        irq
);
  wire clk   = s_axi_aclk;
  wire rst_n = s_axi_aresetn;

  // ---------------------------------------------------------------- write channel
  logic        aw_got, w_got;
  logic [19:0] awaddr_q;
  logic [31:0] wdata_q;
wire         do_wr = aw_got && w_got && !s_axi_bvalid;

  assign s_axi_awready = !aw_got && !s_axi_bvalid;
  assign s_axi_wready  = !w_got  && !s_axi_bvalid;
  assign s_axi_bresp   = 2'b00;
  assign s_axi_rresp   = 2'b00;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      aw_got <= 1'b0;
      w_got  <= 1'b0;
      s_axi_bvalid <= 1'b0;
    end else begin
      if (s_axi_awvalid && s_axi_awready) begin aw_got <= 1'b1; awaddr_q <= s_axi_awaddr; end
      if (s_axi_wvalid  && s_axi_wready)  begin w_got  <= 1'b1; wdata_q  <= s_axi_wdata;  end
      if (do_wr) begin
        aw_got <= 1'b0;
        w_got  <= 1'b0;
        s_axi_bvalid <= 1'b1;
      end else if (s_axi_bvalid && s_axi_bready) begin
        s_axi_bvalid <= 1'b0;
      end
    end
  end

  // ---------------------------------------------------------------- registers
  logic [9:0]        r_in_w, r_out_w, r_out_h;
  logic [10:0]       r_m_total;
  logic [7:0]        r_cing, r_og_count;
  logic [2:0]        r_ksize;
  logic [1:0]        r_act;
  logic [4:0]        r_shift;
  logic [WGT_AW-1:0] r_wgt_base;
  logic [6:0]        r_bias_base;
  logic              done_sticky, start_pulse;
  logic              core_busy, core_done;
  logic [31:0]       core_cycles;

  logic [1:0]        r_sin_target;
  logic [15:0]       r_sin_base, r_sin_count, r_sout_base, r_sout_count;
  logic              r_pool_s2;
  logic              sin_arm_p, sout_start_p, pool_start_p;
  logic              sin_done_sticky, sout_done_sticky, pool_done_sticky;
  logic              sin_busy, sout_busy, sin_done_p, sout_done_p, pool_busy, pool_done;

  wire [3:0] wsel = awaddr_q[19:16];

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      done_sticky      <= 1'b0;
      start_pulse      <= 1'b0;
      sin_arm_p        <= 1'b0;
      sout_start_p     <= 1'b0;
      pool_start_p     <= 1'b0;
      sin_done_sticky  <= 1'b0;
      sout_done_sticky <= 1'b0;
      pool_done_sticky <= 1'b0;
    end else begin
      start_pulse  <= 1'b0;
      sin_arm_p    <= 1'b0;
      sout_start_p <= 1'b0;
      pool_start_p <= 1'b0;
      if (core_done)   done_sticky      <= 1'b1;
      if (sin_done_p)  sin_done_sticky  <= 1'b1;
      if (sout_done_p) sout_done_sticky <= 1'b1;
      if (pool_done)   pool_done_sticky <= 1'b1;
      if (do_wr && wsel == 4'd0) begin
        case (awaddr_q[7:2])
          6'h00: begin
            if (wdata_q[0] && !core_busy) begin start_pulse <= 1'b1; done_sticky <= 1'b0; end
            if (wdata_q[1]) done_sticky <= 1'b0;
          end
          6'h02: r_in_w      <= wdata_q[9:0];
          6'h03: begin r_out_w <= wdata_q[9:0]; r_out_h <= wdata_q[25:16]; end
          6'h04: begin r_cing  <= wdata_q[7:0]; r_og_count <= wdata_q[23:16]; end
          6'h05: begin r_ksize <= wdata_q[2:0]; r_act <= wdata_q[5:4]; r_shift <= wdata_q[12:8]; end
          6'h06: r_m_total   <= wdata_q[10:0];
          6'h07: r_wgt_base  <= wdata_q[WGT_AW-1:0];
          6'h08: r_bias_base <= wdata_q[6:0];
6'h0C: r_sin_target <= wdata_q[1:0];
          6'h0D: r_sin_base   <= wdata_q[15:0];
          6'h0E: begin r_sin_count <= wdata_q[15:0]; sin_arm_p <= 1'b1; sin_done_sticky <= 1'b0; end
          6'h0F: r_sout_base  <= wdata_q[15:0];
          6'h10: begin r_sout_count <= wdata_q[15:0]; sout_start_p <= 1'b1; sout_done_sticky <= 1'b0; end
          6'h12: if (wdata_q[0]) begin
            r_pool_s2 <= wdata_q[1]; pool_start_p <= 1'b1; pool_done_sticky <= 1'b0;
          end
          default: ;
        endcase
      end
    end
  end

  assign irq = done_sticky;

  // ---------------------------------------------------------------- memory write decode
  wire in_we        = do_wr && (wsel == 4'd1);
  wire wgt_we       = do_wr && (wsel == 4'd2);
  wire lite_bias_we = do_wr && (wsel == 4'd3);

  // stream-side write ports (priority over AXI-Lite; do not mix both while loading)
  logic              str_in_we, str_wgt_we, str_bias_we;
  logic [IN_AW-1:0]  str_in_addr;
  logic [WGT_AW-1:0] str_wgt_addr;
  logic [63:0]       str_wdata;
  logic [9:0]        str_bias_idx;
  logic [31:0]       str_bias_wdata;
  logic              str_out_sel;
  logic [OUT_AW-1:0] str_out_raddr;
  logic [63:0]       str_out_rdata;

  // ---------------------------------------------------------------- read channel
  typedef enum logic [1:0] {R_IDLE, R_M1, R_M2, R_RESP} rstate_t;
  rstate_t     rstate;
  logic [19:0] araddr_q;
  logic [31:0] reg_rd, out_rdata;

  always_comb begin
    case (s_axi_araddr[7:2])
      6'h01:   reg_rd = {28'd0, pool_done_sticky, pool_busy, done_sticky, core_busy};
      6'h02:   reg_rd = {22'd0, r_in_w};
      6'h03:   reg_rd = {6'd0, r_out_h, 6'd0, r_out_w};
      6'h04:   reg_rd = {8'd0, r_og_count, 8'd0, r_cing};
      6'h05:   reg_rd = {19'd0, r_shift, 2'd0, r_act, 1'b0, r_ksize};
      6'h06:   reg_rd = {21'd0, r_m_total};
      6'h07:   reg_rd = 32'(r_wgt_base);
      6'h08:   reg_rd = 32'(r_bias_base);
      6'h09:   reg_rd = core_cycles;
      6'h0A:   reg_rd = 32'h5954_0001;
      6'h0B:   reg_rd = {16'd0, 8'(ENC_AG), 8'(TRUNC_K)};
      6'h11:   reg_rd = {28'd0, sout_done_sticky, sout_busy, sin_done_sticky, sin_busy};
      default: reg_rd = 32'd0;
    endcase
  end

  assign s_axi_arready = (rstate == R_IDLE);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      rstate       <= R_IDLE;
      s_axi_rvalid <= 1'b0;
    end else begin
      case (rstate)
        R_IDLE: if (s_axi_arvalid) begin
          araddr_q <= s_axi_araddr;
          if (s_axi_araddr[19:16] == 4'd0) begin
            s_axi_rdata  <= reg_rd;
            s_axi_rvalid <= 1'b1;
            rstate       <= R_RESP;
          end else if (s_axi_araddr[19:16] == 4'd4) begin
            rstate <= R_M1;
          end else begin
            s_axi_rdata  <= 32'd0;
            s_axi_rvalid <= 1'b1;
            rstate       <= R_RESP;
          end
        end
        R_M1: rstate <= R_M2;
        R_M2: begin
          s_axi_rdata  <= out_rdata;
s_axi_rvalid <= 1'b1;
          rstate       <= R_RESP;
        end
        R_RESP: if (s_axi_rready) begin
          s_axi_rvalid <= 1'b0;
          rstate       <= R_IDLE;
        end
        default: rstate <= R_IDLE;
      endcase
    end
  end

  // ---------------------------------------------------------------- engine
  conv_core #(
    .TRUNC_K(TRUNC_K), .ENC_AG(ENC_AG), .IN_AW(IN_AW), .WGT_AW(WGT_AW), .OUT_AW(OUT_AW)
  ) u_core (
    .clk, .rst_n,
    .start(start_pulse),
    .in_w(r_in_w), .out_w(r_out_w), .out_h(r_out_h), .m_total(r_m_total),
    .cing(r_cing), .og_count(r_og_count), .ksize(r_ksize),
    .act_mode(r_act), .shift(r_shift), .wgt_base(r_wgt_base), .bias_base(r_bias_base),
    .busy(core_busy), .done(core_done), .cycles(core_cycles),
    .in_we,   .in_idx(awaddr_q[2 +: IN_AW+1]),   .in_wdata(wdata_q),
    .wgt_we,  .wgt_idx(awaddr_q[2 +: WGT_AW+1]), .wgt_wdata(wdata_q),
    .bias_we(lite_bias_we | str_bias_we),
    .bias_idx(str_bias_we ? str_bias_idx : awaddr_q[2 +: 10]),
    .bias_wdata(str_bias_we ? str_bias_wdata : wdata_q),
    .out_ridx(araddr_q[2 +: OUT_AW+1]), .out_rdata,
    .s_in_we(str_in_we), .s_in_addr(str_in_addr),
    .s_wgt_we(str_wgt_we), .s_wgt_addr(str_wgt_addr), .s_wdata(str_wdata),
    .s_out_sel(str_out_sel), .s_out_raddr(str_out_raddr), .s_out_rdata(str_out_rdata),
    .pool_start(pool_start_p), .pool_stride2(r_pool_s2), .pool_busy, .pool_done
  );

  // ---------------------------------------------------------------- AXI-Stream (AXI DMA) bridge
  assign m_axis_tkeep = 8'hFF;

  axis_dma_if #(.IN_AW(IN_AW), .WGT_AW(WGT_AW), .OUT_AW(OUT_AW)) u_dma_if (
    .clk, .rst_n,
    .sin_arm(sin_arm_p), .sin_target(r_sin_target), .sin_base(r_sin_base), .sin_count(r_sin_count),
    .sout_start(sout_start_p), .sout_base(r_sout_base), .sout_count(r_sout_count),
    .sin_busy, .sout_busy, .sin_done(sin_done_p), .sout_done(sout_done_p),
    .s_axis_tdata, .s_axis_tvalid, .s_axis_tready,
    .m_axis_tdata, .m_axis_tvalid, .m_axis_tready, .m_axis_tlast,
    .in_we(str_in_we), .in_addr(str_in_addr), .wgt_we(str_wgt_we), .wgt_addr(str_wgt_addr),
    .wr_data(str_wdata),
    .bias_we(str_bias_we), .bias_idx(str_bias_idx), .bias_wdata(str_bias_wdata),
    .out_rd_sel(str_out_sel), .out_raddr(str_out_raddr), .out_rdata(str_out_rdata)
  );
endmodule