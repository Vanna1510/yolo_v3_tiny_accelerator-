`timescale 1ns/1ps

// Generic simple dual-port RAM: 1 write port, 1 registered-read port (read-first on collision).
module simple_dp_ram #(
  parameter int DW = 32,
  parameter int AW = 10
)(
  input  logic          clk,
  input  logic          we,
  input  logic [AW-1:0] waddr,
  input  logic [DW-1:0] wdata,
  input  logic [AW-1:0] raddr,
  output logic [DW-1:0] rdata
);
  logic [DW-1:0] mem [0:(1<<AW)-1];

  always_ff @(posedge clk) begin
    if (we) mem[waddr] <= wdata;
    rdata <= mem[raddr];
  end
endmodule

// 64-bit core-side read memory written by the host in 32-bit words (word index h_idx, bit0 = hi/lo).
module ram_hw32_cr64 #(
  parameter int AW = 12
)(
  input  logic          clk,
  input  logic          h_we,
  input  logic [AW:0]   h_idx,
  input  logic [31:0]   h_wdata,
  input  logic          s_we,      // 64-bit stream write, has priority over the host port
  input  logic [AW-1:0] s_addr,
  input  logic [63:0]   s_wdata,
  input  logic [AW-1:0] c_raddr,
  output logic [63:0]   c_rdata
);
  simple_dp_ram #(.DW(32), .AW(AW)) u_lo (
    .clk(clk), .we(s_we || (h_we && !h_idx[0])),
    .waddr(s_we ? s_addr : h_idx[AW:1]), .wdata(s_we ? s_wdata[31:0] : h_wdata),
    .raddr(c_raddr), .rdata(c_rdata[31:0])
  );
  simple_dp_ram #(.DW(32), .AW(AW)) u_hi (
    .clk(clk), .we(s_we || (h_we && h_idx[0])),
    .waddr(s_we ? s_addr : h_idx[AW:1]), .wdata(s_we ? s_wdata[63:32] : h_wdata),
    .raddr(c_raddr), .rdata(c_rdata[63:32])
  );
endmodule

// 64-bit core-side write memory read by the host in 32-bit words; h_rdata valid 2 cycles after h_ridx.
module ram_cw64_hr32 #(
  parameter int AW = 12
)(
  input  logic          clk,
  input  logic          c_we,
  input  logic [AW-1:0] c_waddr,
  input  logic [63:0]   c_wdata,
  input  logic [AW:0]   h_ridx,
  output logic [31:0]   h_rdata,
  input  logic          s_sel,     // 64-bit read port (stream / pooling) overrides the host read address
  input  logic [AW-1:0] s_raddr,
  output logic [63:0]   s_rdata    // valid one cycle after s_raddr
);
  logic [31:0] lo, hi;
  logic        sel_q;
  wire  [AW-1:0] raddr = s_sel ? s_raddr : h_ridx[AW:1];

  simple_dp_ram #(.DW(32), .AW(AW)) u_lo (
    .clk(clk), .we(c_we), .waddr(c_waddr), .wdata(c_wdata[31:0]),
    .raddr(raddr), .rdata(lo)
  );
  simple_dp_ram #(.DW(32), .AW(AW)) u_hi (
    .clk(clk), .we(c_we), .waddr(c_waddr), .wdata(c_wdata[63:32]),
    .raddr(raddr), .rdata(hi)
  );

  always_ff @(posedge clk) sel_q <= h_ridx[0];
  assign h_rdata = sel_q ? hi : lo;
  assign s_rdata = {hi, lo};
endmodule