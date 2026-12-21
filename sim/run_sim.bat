@echo off
rem Usage: run_sim.bat [tb_top|tb_systolic_array|tb_booth_r4_mult] [TRUNC_K] [ENC_AG]
rem Requires Vivado's xvlog/xelab/xsim on PATH (run settings64.bat first).
setlocal
set TB=%1
if "%TB%"=="" set TB=tb_top
set TK=%2
if "%TK%"=="" set TK=0
set AG=%3
if "%AG%"=="" set AG=0

cd /d %~dp0
if not exist work mkdir work
cd work

set RTL=..\..\rtl
call xvlog -sv -d TB_TRUNC_K=%TK% -d TB_ENC_AG=%AG% %RTL%\booth_pkg.sv %RTL%\booth_r4_mult.sv %RTL%\pe.sv %RTL%\systolic_array.sv %RTL%\im2col_gen.sv %RTL%\mem_wrappers.sv %RTL%\post_process.sv %RTL%\maxpool_unit.sv %RTL%\axis_dma_if.sv %RTL%\conv_ctrl.sv %RTL%\conv_core.sv %RTL%\yolo_conv_accel_top.sv ..\..\tb\%TB%.sv || exit /b 1
call xelab -debug typical %TB% -s %TB%_sim || exit /b 1
call xsim %TB%_sim -runall