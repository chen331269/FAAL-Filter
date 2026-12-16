# FAAL 侧链版（side-chain）：原理与实测

> 2026-12-17。主脚本 `hosts/motionstudio/faal_sidechain.rhai`（32,541 B，sha256 `af46d764…35b2`）。脚本默认值 = 基础层；开镜层只覆盖 `FAAL_SIGN_CHANGE_THR=0`；开火层再覆盖 `FAAL_ENABLE_VECTOR_REVERSAL=0`。

## 1. 一句话

把 FAAL 拆成两条流：

- **判官流**：5 ms 快照 + 3 槽窗口（新→旧）重播，喂 ramp13 检测核（去掉 payback / One Euro），只输出每轴增益 `gain = (1 − hyst) × freeze`；
- **数据流**：真实 1000 Hz 陀螺样本**原样直通**，逐行乘「最新判官增益」（零阶保持）；payback 账本与 pitch One Euro 在真实流上按真实 dt 计算。

→ 判断还是那套「放大镜」（重播放大触发），但数据不再被降采样/重播，**零延迟**。

## 2. 判官流

- `this.ta += rdt`；每满 5 ms 取 `[sample.x, sample.y, sample.z]` 作快照压入 3 槽 ring；ring 满后，把窗口按 **新→旧** 推 2 条 + 最新一条（`[n, n-1, n-2]`）进 pend。
- 每调用最多 1 行，`tr` 节流 1.667 ms/行（≈600 行/s），`pend ≤ 9`。
- 每行跑 ramp13 检测核心原文：report/period 估计 → 1 ms 步进时钟（`max_steps = 1`）→ 非有限守卫 → 轴向映射（`components > 2` 用 roll/yaw）→ 停止分（turnHold/brakeHold）→ 符号突变 / 矢量反转 → hyst / freeze 窗。
- 判官流里**没有** payback、**没有** One Euro：它们在生成时被物理移除（生成器 `_mksidechain.py`）。
- 给数据流的输出：`this.G = [gain_yaw, gain_pitch, freeze_rem_yaw, freeze_rem_pitch]`（`:511`），`gain ∈ [0,1]`。

## 3. 数据流

- 每个真实样本：`out = in × gain`（逐轴，`gain` = 判官上次写下的值，零阶保持）；z / roll 不动。
- pitch 的 One Euro、payback 的 `led` 账本按**真实 dt** 在真实流上跑：
  - `led += (in − out) · dt`（clamp ±`led_max_deg`）
  - payback：smoothstep 窗口（2×`pay_lin_ms`）限速补回，`cap ≤ pay_max_dps`，`|in| ≥ pay_gate_dps` 才补，不超债务
- 没有用 `oyaw/yaw` 的比值（不产生 0/0）。

## 4. 实测（2026-12-17）

### 4.1 离线回放（tuned 14,791 行 / 16.6 s）

| | 抑制 % | 窗数 | p50 (ms) |
|---|---|---|---|
| base（无包装 1000 Hz） | 36.95 | 84 | 45 |
| delay1（旧→新窗口） | 44.02 | 129 | 28 |
| delay1rev（新→旧） | 49.39 | 188 | 3.0 |
| **sidechain** | **49.30** | **87** | **47.0** |

- ops（/4096）：sidechain **单开** mean 1171.8 / p50 1435 / p95 1623 / p99 1688 / **max 1788**（~44%）；ray_sync corr=2 单开 max 2059；两者**同开** mean 3225.7 / p95 3679 / **max 3840**（余 256，~6%）；独立最坏界 3849。>4096：0/14791。
- 真 FilterChain（双滤镜）冒烟：bypassed = false，err = None。

### 4.2 真机抓包（DS4 1000 Hz，70.1 s，63,206 行，892 行/s）

- sidechain：active 14,336 → suppressed 9,505 = **66.30%**，169 窗，p50 50 ms，bypassed 0。
- delay1rev：68.09%，274 窗，35 ms，0。
- base：**bypassed=1**（Script terminated，max_us 7949 > 5 ms）。
- 数据保留：输出行 = 输入行 63,206；`out == prev` 只有 0.6%（d1rev 33.7%）。
- 比值（active 行 out/in）：<0.5 占 66.3%、0.5–0.95 15.1%、0.95–1.05 16.0%、>1.05 2.5%。
- **延迟**：Δin↔Δout 互相关峰值 **lag 0**（yaw 0.552；lag1 0.331；d1rev 全 0.07–0.09 不对齐）→ 数据零延迟；增益变化滞后 0–5 ms。

### 4.3 250 Hz 单样本（把 DS4 降采样成 250 Hz）与正版 NS 3 样本流

| 流 | sidechain | d1rev |
|---|---|---|
| DS4 → 250 Hz 单样本（17,532 行） | 91.19% / 152 窗 / 60 ms | 87.36% / 157 / 56 |
| 正版 NS 3 样本（17,505 行，dt 4.67 ms） | 87.98% / 350 窗 / 65 ms | 83.15% / 423 / 66 |

同区间，但**注意**：输入 250 Hz 时调用只有 250 次/s → 判官每调用 ≤1 行 → 判官只能消化 250 行/s（应 600）→ 虚拟时间 0.42× → 该数字含「判官被拖慢」成分；严格仿 250 Hz 设备要改 wrapper（一次调用多行判官，ops 吃紧）。

## 5. 风险 / 未验证

- ops 余量只有 ~6%（与 ray_sync corr=2 同开 3840/4096；sidechain 单开 max 1788）；长时或其它滤镜同开时可能超 → 超了会被旁路。
- 250 Hz 单样本设备下判官被调用率拖慢（见 4.3）。
- 时间长、更多动作、5 ms 墙钟、`components>2` 的 roll 分支、NaN 注入未验证。
- 判官流有 0–5 ms 的判断滞后（是增益变化的滞后，不是数据延迟）。

## 6. 来源

- 生成器：`_mksidechain.py`；内核：`faal_ramp13.rhai`（= ramp6 内核，sha 03957EE5…）。
- 离线工具：`faal-window`（modes: base/window/delay1/delay1rev/sidechain …）。

## 7. C 库（faal.h）

C99 单头 `faal.h` 是同一算法的 C 移植（double；同样顺序；默认值=基础层）。`faal_process(&f, v, components, dt_s)` 每真实样本一次。回放 `faal_in_tuned.txt` 14,791 行：C 输出与 Rhai 侧链 dump 逐行相同（6 位小数）。示例见 `examples/faal_example.c`。
