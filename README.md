# fp_dot2 · 每拍一笔的 FP16 / BF16 融合双乘积

`res = RNE_FP32(a × b + c × d)`。同一笔使用相同格式，允许下一拍切换。所有次正规数参与运算，最终只做一次舍入。顶层为 [rtl/fp_dot2.v](rtl/fp_dot2.v)，仅需这一个文件即可集成。

- [设计方案、接口、位宽证明、面积与时序](docs/design.md)
- [验证报告和验收边界](docs/verification.md)
- [SystemVerilog 计分板](tb/tb_fp_dot2.sv) · [SV 精确参考包](tb/sv_oracle.sv) · [向量生成与整数模型](tb/vectors.py)
- [原始结果](reports/) · [复现实验的 Makefile](Makefile)

## 接入示例

```verilog
fp_dot2 #(.STAGES(1)) u_dot (
    .clk(clk), .rst_n(rst_n),
    .in_valid(in_valid), .fmt_bf16(fmt_bf16),
    .a(a), .b(b), .c(c), .d(d),
    .out_valid(out_valid), .res(res)
);
```

`fmt_bf16=0` 选 FP16，1 选 BF16。同步低有效复位至少覆盖一个上升沿。无 ready，接收端必须能够接收所有有效输出。默认仅保留输出寄存器，输入在 N 沿采样，输出在 N 沿后更新、N+1 沿可由下游捕获。设置 STAGES 为 2 或 3 时分别再多一拍或两拍。所有配置均可连续输入。无效拍忽略 res。

## 复跑

使用 Linux、GNU Make、Bash。在解压后的 fp_dot2 目录运行。仿真不依赖网络，不需要 UVM、DPI 或第三方 Python 包。实验版本为 Python 3.12.14、Icarus Verilog 12.0、Verilator 5.032、G++ 14.2、Yosys 0.52（含 ABC）和 OpenSTA 2.0.17。只做快速测试需要 Python 3 和 Icarus Verilog。

```bash
make quick                         # Icarus，默认配置，含空拍
make quick STAGES=3                # 三级流水和中途复位
make lint                          # Verilog-2001 编译、六配置 Verilator lint
make full                          # Verilator 连续满速 RTL 回归
make bubbles STAGES=3              # 三级，间歇输入
make regress                       # 两种尾数方案 × 三种流水深度，再加一次空拍回归
make oracle                        # SV 524 位参考值逐条复核全部向量
make checker-test                  # 故意翻转期望值的一位，确认计分板报错
make prove                         # Yosys SAT 证明四种移位器实例
```

默认完整集使用 `SEED=2026 RANDOM_N=1000000`，随机数目指两种格式合计。更换种子示例为 `make full STAGES=2 PRENORM=1 SEED=42 RANDOM_N=200000`。快速集固定使用 20,000 条随机输入。完整集生成文件约 66 MiB，按需重建。仿真若失配会打印周期、行号、格式、四个操作数、预期值与实际值。检查具体向量可运行 `sed -n '22p' build/full_2026_1000000.vec`，其中 22 换为失败行号。压缩包附带 [30 条固定答案](tb/known.vec)，可直接用以下命令进行无 Python 冒烟测试。

```bash
iverilog -g2012 -s tb_fp_dot2 -o smoke rtl/fp_dot2.v tb/tb_fp_dot2.sv
vvp smoke +VECTORS=tb/known.vec +EXPECT=30
```

### 综合、时序、门级

```bash
make synth                         # 首次联网获取固定版本的 Nangate45 typical Liberty
make sta                           # 使用上一步的网表，执行 OpenSTA 建立时间检查
make gate                          # Icarus 仿真默认 ABC 映射的门级网表
```

离线时用 `make synth LIB=/path/to/NangateOpenCellLibrary_typical.lib` 代替首条命令。下载地址和 SHA-256 固定在 [synth/area.py](synth/area.py)，库文件不随包分发。若只需默认单组面积，可运行 `python3 synth/area.py --fetch --stages 1 --prenorm 0`。综合脚本为每个配置生成独立的运行脚本、日志、JSON 统计和门级网表。不同版本的综合工具可能改变结果。

复跑结果位于 `build/`，交付时的测量记录位于 `reports/`。文件名中 s 表示寄存器组数，pre 表示是否预规格化，extra 表示附加低位数，abc 表示标准映射，fa 表示先提取全加器。设计参数为编译期常量。面积和时序来自开源库的综合后、布局布线前估计，实际流片请使用目标工艺、设计约束和物理实现结果。
