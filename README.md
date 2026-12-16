# FAAL Filter

**Frame-rate Adaptive Attenuation Layer** — 陀螺仪去抖与反向抑制滤波器（MotionStudio · 侧链版）

本仓库现在只保留当前在役的一版：**FAAL 侧链版**（判官流 + 真实 1000 Hz 数据流），以及一份保留的旧 3D 脚本。旧版本（ramp6 / v19bramp13 / faal_B_* / C 库等）已移除（需要可翻 Git 历史）。

- 主脚本：[`hosts/motionstudio/faal_sidechain.rhai`](hosts/motionstudio/faal_sidechain.rhai)（Rhai，`before_builtin` 阶段）
- 用法/参数：[`hosts/motionstudio/README.md`](hosts/motionstudio/README.md)
- 原理与实测：[`docs/sidechain.md`](docs/sidechain.md)

## 它是什么

FAAL 处理体感瞄准里的三类抖动：静止微颤、甩枪回弹、按键抖动。它不做平滑，而是把陀螺样本乘上一个抑制增益：

```
out = in × (1 − hyst) × freeze_mult
```

- `hyst` 追随一个由「停止分（turn/brake）」和反向检测（符号突变 / 矢量反转）决定的抑制目标：上升 ~2.9 ms、回落 ~28 ms；
- 冻结窗（24 ms 起、可续期、83.3 ms 线性回收）在触发时再乘 `freeze_mul = 0.1`；
- 补回账本（payback）把抑制期间少给的角量之后补回：`led_max_deg = 0.8°`、`pay_lin_ms = 75`、`pay_max_dps = 1.0`、`pay_gate_dps = 2.0`；
- pitch 轴另有一个 One Euro（10 Hz / β 0.02 / dc 1 Hz）。

## 这一版：侧链（判官流 + 数据流）

| | 旧版（如 delay1rev） | **侧链版（本仓库）** |
|---|---|---|
| 喂给检测核的 | 5 ms 快照的 3 槽窗口重播（新→旧）——就是输出流 | 同样的 5 ms 快照 + 3 槽重播，但**只当「判官」**：只产出每轴增益 `gain = (1−hyst)×freeze` |
| 输出数据 | 重播流本身（~600 行/s，有重复值） | **真实 1000 Hz 陀螺样本原样直通**，逐行乘「最新判官增益」（零阶保持） |
| payback / pitch One Euro | 在重播流上算 | 在**真实流**上按**真实 dt** 算 |
| 数据延迟 | 有排队/重采样 | **0**（Δin↔Δout 互相关峰值在 lag 0） |

判官：每 5 ms 取一次当前真实样本压入 3 槽环形缓冲，凑满窗口按「新→旧」推 3 行给 ramp13 检测核（1.667 ms 一行 ≈ 600 行/s，带 tr 节流和 pend≤9）。判官流里没有 payback、没有 One Euro——它只决定「此刻乘多少」。

## 文件

| 路径 | 内容 |
|---|---|
| `hosts/motionstudio/faal_sidechain.rhai` | **主脚本**（32,529 B；sha256 `a4d34f26a110b76a6434c46510bc29462ea9cb06c8bb2653bff07d44826490bc`） |
| `hosts/motionstudio/params/faal_sidechain-base.json` | 基础层（root）：`{}` —— **脚本内置默认值就是基础层** |
| `hosts/motionstudio/params/faal_sidechain-ads.json` | 开镜层：`{"FAAL_SIGN_CHANGE_THR": 0}`（只覆盖这一项） |
| `hosts/motionstudio/params/faal_sidechain-fire.json` | 开火层：`{"FAAL_SIGN_CHANGE_THR": 0, "FAAL_ENABLE_VECTOR_REVERSAL": 0}` |
| `hosts/motionstudio/params/faal_sidechain-MANIFEST.json` | 三层 + sha256 + stage 的清单 |
| `hosts/motionstudio/README.md` | 怎么装、三层怎么填、参数表 |
| `docs/sidechain.md` | 原理、实现细节、实测数据、风险 |
| `docs/algorithm.md` | **为什么**：每个阶段为何这样处理、为何这样运转 |
| `hosts/motionstudio/faal_ps_world_v1.rhai` | 旧的 3D（world-space，raw_gyro 阶段）脚本——仅保留，未跟进新参数 |
| `LICENSE` | MIT |

## 快速上手（MotionStudio）

1. 配置 → 体感 → 自定义滤波 → 添加。
2. 阶段选 **`before_builtin`**；把 `faal_sidechain.rhai` 整个文件贴进脚本框（api_version 1）。
3. **基础层：参数留空**（`params/faal_sidechain-base.json` = `{}`）——脚本内置默认值就是基础层那 24 项。
4. 开镜层、开火层各加同一个脚本一份，参数只填覆盖项：开镜层 `{"FAAL_SIGN_CHANGE_THR": 0}`，开火层 `{"FAAL_SIGN_CHANGE_THR": 0, "FAAL_ENABLE_VECTOR_REVERSAL": 0}`（见 params/）。
5. 该 filter 在 profile 里勾了 `requires_accel`，三层里 `enabled = true`。

### 三层 = 默认值 + 两个开关

脚本默认 = 基础层。开镜层/开火层只需覆盖：

| 参数 | base 基础层（默认） | ads 开镜层 | fire 开火层 |
|---|---|---|---|
| `FAAL_SIGN_CHANGE_THR` | 1.0（默认） | **0** | **0** |
| `FAAL_ENABLE_VECTOR_REVERSAL` | 1.0（默认） | 1.0（默认） | **0** |
| 其余 22 项 | 默认 | 默认 | 默认 |

（示例 profile：开镜层 = 左扳机 `left_trigger` hold 0.5，开火层 = 右扳机 `right_trigger` hold 0.5。）

### 参数表（默认值 = base；改脚本开头的 fallback 即可改默认）

| 参数 | 默认 | 含义 |
|---|---|---|
| `FAAL_HYST_RISE_TIME` | 0.0029 s | 抑制上升时间 |
| `FAAL_HYST_FALL_TIME` | 0.028 s | 抑制回落时间 |
| `FAAL_PEAK_DECAY_TIME` | 0.065 s | 峰值跟踪衰减 |
| `FAAL_FREEZE_DURATION_SEC` | 0.024 s | 冻结窗长度 |
| `suppress_thr` | 0.55 | hyst 低于它时停止续期/开始收窗 |
| `freeze_mul` | 0.1 | 冻结期间泄漏比例 |
| `freeze_rec_ms` | 83.3333 ms | 冻结窗线性回收时长 |
| `freeze_in_ms` | 0 | 冻结进入包络（0 = 不使用） |
| `led_max_deg` | 0.8° | payback 账本上限 |
| `pay_lin_ms` | 75 ms | payback 窗口（smoothstep，2× 窗口） |
| `pay_max_dps` | 1.0 °/s | payback 最大速率 |
| `pay_gate_dps` | 2.0 °/s | 输入低于它不补回 |
| `rev_freeze_dps` | 120 °/s | `sign_thr=0` 时参考速度下限（低于只 dip、不 arm 冻结窗） |
| `FAAL_SIGN_CHANGE_THR` | 1.0 | 符号突变阈值（>0 启用符号检测；0 = 只用矢量反转） |
| `FAAL_ENABLE_VECTOR_REVERSAL` | 1.0 | 矢量反转 override |
| `FAAL_DIR_CHANGE_ANGLE_RAD` | 0.725 rad | 反转角度阈值 |
| `FAAL_DIR_CHANGE_MAG_RATIO` | 0.0 | 反转幅度比门 |
| `FAAL_SMOOTH_TIME_SEC` | 0.0075 s | 反转参考向量的低通 |
| `oe_on` | 1 | pitch One Euro 开关 |
| `y_min_cutoff_hz` | 10 Hz | One Euro min cutoff |
| `y_beta` | 0.02 | One Euro beta |
| `y_dcutoff_hz` | 1 Hz | One Euro dc cutoff（去直流） |
| `max_steps` | 1 | 内部 1 ms 步进每调用最多步数 |
| `report_ms` | 0 | 报告周期（0 = 关闭） |

## 实测（2026-12-17，DS4 1000 Hz）

- 离线 14,791 行 tuned：抑制 **49.30%**（3,870 / 7,835 active），87 个窗，p50 47.0 ms。
- 真机 70.1 s（63,206 行，892 行/s）：抑制 **66.30%**，169 窗，p50 50 ms，bypassed = 0。
- 数据保留：输出行 = 输入行（63,206），**99.4% 的行逐行变化**（重复 0.6%）；旧 delay1rev 33.7% 行是重复值。
- 延迟：Δin↔Δout 互相关峰值在 **lag 0**（yaw 0.552；lag1 0.331）→ 数据零延迟。判官的判断/增益变化滞后 0–5 ms（不是数据延迟）。
- ops（和 `ray_sync` corr=2 同开）：max **3840 / 4096**，余 ~6%；超 4096 会被引擎旁路（输出 = 原值）。

## 许可

MIT，见 [LICENSE](LICENSE)。Copyright (c) 2026 chen331269

## C 库（faal.h）——接进别的程序

`faal.h` 是 **C99 单头文件**，语义和 `hosts/motionstudio/faal_sidechain.rhai` 完全一致（同一套判官流 + 数据流，同一个默认值 = 基础层）。内部用 `double`（对应 Rhai 的 f64）。

```c
#include "faal.h"
Faal f; FaalParams p;
faal_defaults(&p);              /* = 基础层 */
/* 开镜层只改这一个: */  p.sign_thr = 0.0;   /* FAAL_SIGN_CHANGE_THR */
/* 开火层再改这个:   */  p.rev_on  = 0.0;    /* FAAL_ENABLE_VECTOR_REVERSAL */
faal_init(&f, &p);
double v[3] = { yaw_dps, pitch_dps, 0.0 };
faal_process(&f, v, 2, dt_seconds);   /* 每个真实样本调用一次；原地改 v */
```
- `faal_defaults()` → 基础层（24 项，见 `docs/params.md`）；字段名与参数对应：`rise/fall/peak_decay/freeze/suppress_thr/freeze_mul/smooth_time/rev_on/rev_angle_rad/rev_mag/rev_freeze_dps/sign_thr/report/max_steps/led_max_deg/pay_tau/pay_max_dps/pay_gate_dps/freeze_rec/freeze_in/pay_lin/oe_on/y_min_cutoff_hz/y_beta/y_dcutoff_hz/peak_min/fall_fast`。
- `faal_init(&f,&p)` 之后每个真实样本调 `faal_process(&f, v, components, dt_s)`；`components=2` → v={yaw,pitch,_}，`components=3` → v={roll,pitch,yaw}。
- 完整示例：`examples/faal_example.c`。
- **验证**：C 版在 `faal_in_tuned.txt`（14,791 行，1 kHz DS4 回放）上逐行输出与 Rhai 侧链 dump **完全相同（6 位小数，最大差 0）**。早先转译“数学上对不齐”的原因未留档，这次按同一顺序、double、连 `cos` 的 Taylor 近似都照搬。
