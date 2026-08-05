# Verilator flat 与 hierarchical 对比

`RTL/top/soc_top.sv` 是统一的 SoC 顶层：`riscv_core` 的 store 观测端口接入 `noc_crossbar`，再由 `noc_sdram_adapter` 驱动 `sdram_model`。它用于比较编译组织方式；CPU 原有的内部 instruction/data memory 行为未被改变。

`RTL/top/hierarchical.vlt` 使用 `hier_block -module "riscv_core"` 将 CPU 标为层级块，避免在 RTL 源码中写入 Verilator metacomment。该配置仅在 `hierarchical` 模式加载；flat 模式不加载。仅传入 `--hierarchical` 而不标记任何模块不会产生真正的分层结果。

一条命令完成 Verilator SystemC 模型生成、模型库编译和 CMake 仿真程序编译：

```bash
chmod +x RTL/verilator_compile.sh
RTL/verilator_compile.sh flat
RTL/verilator_compile.sh hierarchical
```

脚本使用 `verilator --sc` 生成 SystemC 模型库，并调用该目录的 Makefile 生成 `libVsoc_top.a`，最后自动调用 CMake。两种模式默认输出为 `RTL/soc_top_flat_obj_dir` 和 `RTL/soc_top_hierarchical_obj_dir`，SystemC 可执行文件分别为 `build/systemc-flat/soc_top_systemc` 与 `build/systemc-hierarchical/soc_top_systemc`。`flat` 不加 `--hierarchical`；`hierarchical` 仅额外加入该选项。可用 `VERILATOR=/path/to/verilator`、`OBJ_DIR=/path/to/output`、`BUILD_DIR=/path/to/build` 或 `JOBS=N` 覆盖工具、模型目录、CMake 构建目录和并行度。

脚本完成后可运行对应的仿真程序：

```bash
./build/systemc-flat/soc_top_systemc
```

分层版本对应为 `./build/systemc-hierarchical/soc_top_systemc`。

脚本显式绕过 `ccache`，避免只读 home 目录导致模型库构建失败。若想自动连续构建、运行并输出目录大小，可继续使用 `scripts/compare_verilator_modes.sh`。

为获得有意义的结果，请在干净的 `build/` 下各运行至少两次：首次包含生成与 C++ 编译开销，随后一次更能反映增量构建。比较时保持 Verilator 版本、`-CFLAGS`、源码和并行度一致。
