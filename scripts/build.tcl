# Usage: vivado -mode batch -source scripts/build.tcl [-tclargs <TRUNC_K> <ENC_AG> <impl|bd>]
#   Creates the Zybo Z2 project, block design (PS7 + yolo_conv_accel_top on M_AXI_GP0 @ 100 MHz),
#   and (with "impl") runs synthesis, implementation and bitstream generation.
# Requires the Digilent board files (https://github.com/Digilent/vivado-boards) for the PS7 DDR preset.

set trunc_k 3
set enc_ag  0
set mode    "impl"
if {$argc >= 1} { set trunc_k [lindex $argv 0] }
if {$argc >= 2} { set enc_ag  [lindex $argv 1] }
if {$argc >= 3} { set mode    [lindex $argv 2] }

set root [file normalize [file join [file dirname [info script]] ..]]
set proj yolotiny_zybo

create_project $proj $root/vivado -part xc7z010clg400-1 -force

if {[catch {set_property board_part digilentinc.com:zybo-z2:part0:1.0 [current_project]}]} {
  puts "ERROR: Zybo Z2 board files not found. Install them into <Vivado>/data/boards/board_files and retry."
  exit 1
}

add_files [glob $root/rtl/*.sv]
set_property file_type SystemVerilog [get_files *.sv]
add_files -fileset sim_1 [glob $root/tb/*.sv]
set_property file_type SystemVerilog [get_files -of_objects [get_filesets sim_1] *.sv]
update_compile_order -fileset sources_1

# ---------------------------------------------------------------- block design
create_bd_design system

set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
  -config {make_external "FIXED_IO, DDR" apply_board_preset "1" Master "Disable" Slave "Disable"} $ps
set_property -dict [list \
  CONFIG.PCW_USE_M_AXI_GP0 {1} \
  CONFIG.PCW_USE_S_AXI_HP0 {1} \
  CONFIG.PCW_S_AXI_HP0_DATA_WIDTH {64} \
  CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
  CONFIG.PCW_USE_FABRIC_INTERRUPT {1} \
  CONFIG.PCW_IRQ_F2P_INTR {1}] $ps

set acc [create_bd_cell -type module -reference yolo_conv_accel_top accel]
set_property -dict [list CONFIG.TRUNC_K $trunc_k CONFIG.ENC_AG $enc_ag] $acc

set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 dma]
set_property -dict [list \
  CONFIG.c_include_sg {0} \
  CONFIG.c_sg_include_stscntrl_strm {0} \
  CONFIG.c_include_mm2s {1} \
  CONFIG.c_include_s2mm {1} \
  CONFIG.c_m_axi_mm2s_data_width {64} \
  CONFIG.c_m_axis_mm2s_tdata_width {64} \
  CONFIG.c_m_axi_s2mm_data_width {64} \
  CONFIG.c_sg_length_width {23}] $dma

# PS GP0 -> accelerator AXI-Lite and DMA control; DMA masters -> PS HP0 (DDR)
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
  -config {Master "/ps7/M_AXI_GP0" Clk "Auto"} [get_bd_intf_pins accel/s_axi]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
  -config {Master "/ps7/M_AXI_GP0" Clk "Auto"} [get_bd_intf_pins dma/S_AXI_LITE]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
  -config {Slave "/ps7/S_AXI_HP0" Clk "Auto"} [get_bd_intf_pins dma/M_AXI_MM2S]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
  -config {Slave "/ps7/S_AXI_HP0" Clk "Auto"} [get_bd_intf_pins dma/M_AXI_S2MM]
connect_bd_intf_net [get_bd_intf_pins dma/M_AXIS_MM2S] [get_bd_intf_pins accel/s_axis]
connect_bd_intf_net [get_bd_intf_pins accel/m_axis]    [get_bd_intf_pins dma/S_AXIS_S2MM]
connect_bd_net [get_bd_pins accel/irq] [get_bd_pins ps7/IRQ_F2P]

assign_bd_address
foreach s [get_bd_addr_segs -of_objects [get_bd_addr_spaces ps7/Data]] {
  if {[string match *accel* $s]} {
    set_property offset 0x43C00000 $s
    set_property range 1M $s
  }
  if {[string match *dma* $s]} {
    set_property offset 0x40400000 $s
  }
}

validate_bd_design
save_bd_design

make_wrapper -files [get_files $root/vivado/$proj.srcs/sources_1/bd/system/system.bd] -top
add_files -norecurse $root/vivado/$proj.gen/sources_1/bd/system/hdl/system_wrapper.v
set_property top system_wrapper [current_fileset]
update_compile_order -fileset sources_1

if {$mode eq "impl"} {
  launch_runs synth_1 -jobs 4
  wait_on_run synth_1
  launch_runs impl_1 -to_step write_bitstream -jobs 4
  wait_on_run impl_1
  open_run impl_1
  report_utilization -file $root/vivado/utilization.rpt
  report_timing_summary -file $root/vivado/timing.rpt
  report_power -file $root/vivado/power.rpt
  file mkdir $root/vivado/export
  write_hw_platform -fixed -include_bit -force $root/vivado/export/system.xsa
}