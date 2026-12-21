# YOLOv3-tiny CNN accelerator (im2col + systolic array + approximate Booth radix-4), Zybo Z2

Target: Zybo Z2 (xc7z010clg400-1), Vivado, SystemVerilog. Dataset: MIO-TCD (11 classes).

## Architecture

```
PS (ARM)  --AXI-Lite GP0-->  yolo_conv_accel_top   (registers, buffer windows)
DDR <-HP0-> Xilinx AXI DMA <--AXI-Stream 64b-->  axis_dma_if
                               `- conv_core
                                   conv_ctrl      layer sequencer (og x reduction-block loop)
                                   im2col_gen     address generator: 1 vector (8 ch) / cycle from input BRAM
                                   systolic_array 8x8 weight-stationary, PE = booth_r4_mult + 20-bit psum
                                   acc BRAM       INT32 accumulators, bias injected on first block
                                   post_process   leaky(1/8)/ReLU -> rounding >> shift -> int8
                                   maxpool_unit   in-place 2x2 max-pool (stride 1 or 2) on the output RAM
```

- Data movement: weights, biases and input tiles stream DDR -> accelerator through AXI DMA MM2S (`SIN_*` registers choose
  the target buffer and base); results stream back through S2MM (`SOUT_*`). The AXI-Lite windows remain as a fallback
  (`ACCEL_USE_DMA 0` in `sw/accel.h`). Do not mix both paths during one transfer.
- Max-pool: after a conv run, `POOL_CTRL` pools the tile in the output RAM (Darknet edge clipping). Stride 2 needs even tile
  origins/sizes (the driver ensures this); stride 1 (the 13x13 layer) needs the whole layer in one tile.

- GEMM view: `out[M x 8] += im2col[M x 8] * W[8 x 8]` per reduction block (8 = one channel group at one (ky,kx)).
  Per output-channel group (8 ch): `K*K*Cin/8` blocks; each loads 8x8 weights (8 cycles) and streams M pixels.
- Booth multiplier: weight is the recoded operand, no DSP. Two knobs in `booth_pkg.sv` / top parameters:
  - `TRUNC_K`: drop partial-product columns below K, plus gated mean compensation (default 3).
  - `ENC_AG`: lowest N Booth groups use a no-2x encoder (default 0). `0,0` is exact.
- Padding is done in software (tile is copied zero-padded); stride-1 convs only (all YOLOv3-tiny convs).
  Route and upsample run on the PS (`sw/ps_layers.c`); YOLO decode is planned for the PS but not implemented yet.
- Capacity (change `IN_AW/WGT_AW/OUT_AW` and `ACCEL_*_WORDS` together): input 4096, weights 8192, output 4096 64-bit words, M <= 1024.
  `sw/accel.c` tiles layers accordingly. Estimated ~40 of 60 BRAM36 on the Z-7010.

Memory map and register fields are documented at the top of `rtl/yolo_conv_accel_top.sv`.
Weight buffer word `(og*RB + rb)*8 + k` has byte `n` = `W[og*8+n][ky][kx][cg*8+k]`, `rb = (ky*K+kx)*Cin/8 + cg`.

## Hardware / software partition

On the accelerator (PL):

| Part | Where |
|---|---|
| Conv, all stride-1 (3x3 and 1x1), 8x8 weight-stationary systolic array of approximate Booth radix-4 PEs | `conv_core`, `systolic_array`, `pe`, `booth_r4_mult` |
| im2col address generation, 8 channels per cycle | `im2col_gen` |
| INT32 accumulation, bias injected on the first reduction block | acc BRAM in `conv_core` |
| Leaky/ReLU, rounding shift, int8 saturation | `post_process` |
| 2x2 max-pool, stride 1 or 2, in place on the output RAM | `maxpool_unit` |
| Layer sequencing | `conv_ctrl` |
| AXI-Lite registers and buffer windows | `yolo_conv_accel_top` |
| AXI-Stream data path to/from the DMA | `axis_dma_if` |
| BRAM wrappers | `mem_wrappers` |

On the PS (ARM):

| Part | Where |
|---|---|
| Padding, tiling to fit the buffers, register/DMA programming, polling | `sw/accel.c`, `sw/axi_dma.c` |
| Upsample 2x | `upsample2x_nhwc` in `sw/ps_layers.c` |
| Route/concat (with shift to align scales) | `concat_nhwc` in `sw/ps_layers.c` |
| Max-pool software fallback | `maxpool_nhwc` in `sw/ps_layers.c` |
| Self-test against an exact C model | `sw/main.c` |

Not implemented yet:
- Image pre-processing (resize, letterbox, int8 quantisation).
- YOLO decode (sigmoid, anchor/box decoding) and NMS.
- A full network driver running YOLOv3-tiny layer by layer (`main.c` only tests random single layers).

Offline on the PC (`tools/`): dataset conversion, Darknet training, INT8 quantisation/export, approximation-error study.

## Flow

1. Simulation (Vivado xsim on PATH): `sim\run_sim.bat tb_booth_r4_mult`, `sim\run_sim.bat tb_systolic_array`,
   `sim\run_sim.bat tb_top` (optionally `... tb_top 3 0` for TRUNC_K=3, ENC_AG=0; the golden model follows).
2. Bitstream: `vivado -mode batch -source scripts/build.tcl -tclargs 3 0 impl` (needs Digilent Zybo Z2 board files).
   Outputs `vivado/export/system.xsa`, utilisation/timing reports. Accelerator base address 0x43C00000.
3. Vitis: platform from the XSA, standalone app with `sw/*.c` (`main.c` is a self-test against an exact C model, including pooling;
   the AXI DMA is at 0x40400000).
4. Model: train YOLOv3-tiny with Darknet using `model/yolov3-tiny-mio.cfg` on data prepared by
   `python tools/mio_tcd_to_yolo.py --root <MIO-TCD-Localization>`.
5. Quantise: `python tools/quantize_export.py --weights x.weights --calib-dir <imgs>` writes INT8 weights/biases/`model.json`.
6. Approximation study: `python tools/booth_model.py` (error metrics), `python tools/evaluate_approx.py --weights x.weights --image-dir <imgs>`
   (bit-accurate INT8 emulation, SQNR of heads per `TRUNC_K,ENC_AG`; `--selftest` runs with random weights).
   Add mAP by decoding the heads with your detector evaluation code.

## Status / caveats

- No SystemVerilog simulator was available when this was written: the RTL and testbenches are **not yet run**. Run the three testbenches first; the Python models were run.
- Not yet run in simulation: new in this revision are `maxpool_unit.sv` and `axis_dma_if.sv`; `tb_top` covers both (stream and lite paths, pool stride 1/2, odd sizes).
- DMA is single-buffered with polling; next steps are double-buffering input tiles (overlap DMA with compute), interrupts, and a hardware route/upsample.
- Per-layer power-of-two scales with one shift per layer; per-channel scales would improve accuracy.
- Leaky ReLU uses slope 1/8 (Darknet trained with 0.1); fine-tune with 0.125 if accuracy matters.
- Timing: 100 MHz target; if the PE (Booth + add) fails timing, add a pipeline stage inside `booth_r4_mult` and extend the skew/latency (`LAT`) accordingly.
