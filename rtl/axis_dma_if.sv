`timescale 1ns/1ps

// AXI4-Stream <-> buffer bridge for Xilinx AXI DMA (64-bit streams).
//   Receiver (MM2S -> accelerator): armed with target/base/count (beats); each 64-bit beat is written to
//     target 0 = input buffer, 1 = weight buffer (64-bit word address), 2 = bias buffer (2 int32 per beat,
//     base = first channel index). TLAST is ignored; the beat count ends the transfer.
//   Transmitter (accelerator -> S2MM): reads `count` 64-bit words from the output buffer starting at `base`
//     and sends them, TLAST on the last beat.
module axis_dma_if #(
  parameter int IN_AW  = 12,
  parameter int WGT_AW = 13,
  parameter int OUT_AW = 12
)(
  input  logic              clk,
  input  logic              rst_n,

  input  logic              sin_arm,
  input  logic [1:0]        sin_target,
  input  logic [15:0]       sin_base,
  input  logic [15:0]       sin_count,
  input  logic              sout_start,
  input  logic [15:0]       sout_base,
  input  logic [15:0]       sout_count,
  output logic              sin_busy,
  output logic              sout_busy,
  output logic              sin_done,    // 1-cycle pulses
  output logic              sout_done,

  input  logic [63:0]       s_axis_tdata,
  input  logic              s_axis_tvalid,
  output logic              s_axis_tready,
  output logic [63:0]       m_axis_tdata,
  output logic              m_axis_tvalid,
  input  logic              m_axis_tready,
  output logic              m_axis_tlast,

  output logic              in_we,
  output logic [IN_AW-1:0]  in_addr,
  output logic              wgt_we,
  output logic [WGT_AW-1:0] wgt_addr,
  output logic [63:0]       wr_data,
  output logic              bias_we,
  output logic [9:0]        bias_idx,
  output logic [31:0]       bias_wdata,

  output logic              out_rd_sel,
  output logic [OUT_AW-1:0] out_raddr,
  input  logic [63:0]       out_rdata
);
  // ---------------------------------------------------------------- receiver
  typedef enum logic [1:0] {W_IDLE, W_STREAM, W_B0, W_B1} wstate_t;
  wstate_t     ws;
  logic [1:0]  tgt;
  logic [15:0] waddr, wcnt;
  logic [63:0] bbuf;

  assign s_axis_tready = (ws == W_STREAM);
  wire   beat          = s_axis_tvalid && s_axis_tready;

  assign wr_data    = s_axis_tdata;
  assign in_we      = beat && (tgt == 2'd0);
  assign wgt_we     = beat && (tgt == 2'd1);
  assign in_addr    = waddr[IN_AW-1:0];
  assign wgt_addr   = waddr[WGT_AW-1:0];
  assign bias_we    = (ws == W_B0) || (ws == W_B1);
  assign bias_idx   = (ws == W_B1) ? waddr[9:0] + 10'd1 : waddr[9:0];
  assign bias_wdata = (ws == W_B1) ? bbuf[63:32] : bbuf[31:0];
  assign sin_busy   = (ws != W_IDLE);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      ws       <= W_IDLE;
      sin_done <= 1'b0;
    end else begin
      sin_done <= 1'b0;
      case (ws)
        W_IDLE: if (sin_arm && sin_count != 16'd0) begin
          ws    <= W_STREAM;
          tgt   <= sin_target;
          waddr <= sin_base;
wcnt  <= sin_count;
        end

        W_STREAM: if (beat) begin
          wcnt <= wcnt - 16'd1;
          if (tgt == 2'd2) begin
            bbuf <= s_axis_tdata;
            ws   <= W_B0;
          end else begin
            waddr <= waddr + 16'd1;
            if (wcnt == 16'd1) begin ws <= W_IDLE; sin_done <= 1'b1; end
          end
        end

        W_B0: ws <= W_B1;

        W_B1: begin
          waddr <= waddr + 16'd2;
          if (wcnt == 16'd0) begin ws <= W_IDLE; sin_done <= 1'b1; end
          else               ws <= W_STREAM;
        end

        default: ws <= W_IDLE;
      endcase
    end
  end

  // ---------------------------------------------------------------- transmitter
  typedef enum logic [1:0] {R_IDLE, R_RD, R_LAT, R_SEND} rstate_t;
  rstate_t     rs;
  logic [15:0] raddr, rcnt;

  assign out_rd_sel = (rs != R_IDLE);
  assign out_raddr  = raddr[OUT_AW-1:0];
  assign sout_busy  = (rs != R_IDLE);

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      rs            <= R_IDLE;
      m_axis_tvalid <= 1'b0;
      m_axis_tlast  <= 1'b0;
      sout_done     <= 1'b0;
    end else begin
      sout_done <= 1'b0;
      case (rs)
        R_IDLE: if (sout_start && sout_count != 16'd0) begin
          raddr <= sout_base;
          rcnt  <= sout_count;
          rs    <= R_RD;
        end

        R_RD: rs <= R_LAT;

        R_LAT: begin
          m_axis_tdata  <= out_rdata;
          m_axis_tvalid <= 1'b1;
          m_axis_tlast  <= (rcnt == 16'd1);
          rs            <= R_SEND;
        end

        R_SEND: if (m_axis_tready) begin
          m_axis_tvalid <= 1'b0;
          m_axis_tlast  <= 1'b0;
          if (rcnt == 16'd1) begin
            rs        <= R_IDLE;
            sout_done <= 1'b1;
          end else begin
            rcnt  <= rcnt - 16'd1;
            raddr <= raddr + 16'd1;
            rs    <= R_RD;
          end
        end

        default: rs <= R_IDLE;
      endcase
    end
  end
endmodule