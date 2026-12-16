# FAAL 侧链版 —— 为什么这样处理、为什么这样运转

> 这份文档回答「为什么」；参数表与用法看根 README，实测细节看 `docs/sidechain.md`。
> 所有数字来自 2026-12-16/17 的离线回放（tuned 14,791 行）与 DS4 1000 Hz 真机抓包。

## 总原则

FAAL 不做平滑、不做低通。它做的是**增益缩放**：把当前陀螺样本乘一个 0..1 的抑制增益。

```
out = in × (1 − hyst) × freeze_mult
```

不做平滑是因为平滑必然带来延迟；FAAL 只在「正在发生抖动/回弹/反向」的时刻把增益压下去，其余时刻原样放行。

## 1. hyst：抑制量的跟随（上升快、回落慢）

- 上升 ~2.9 ms、回落 ~28 ms（`rise_ms=2.9`、`fall_ms=28`，指数量 `1−exp(−dt/τ)` 帧率无关）。
- 为什么快升慢降：抖动来了要立刻压住（快升）；压住后要慢放，否则增益一放开就抖回去（慢降）。
- 回落速度还依赖当前 hyst（`fastFall = fall×0.446` 只在 hyst 低时生效；`fall_fast_ms>0` 可覆盖）。

## 2. 停止分：为什么要「转向 × 减速」

- `turnLvl` = 当前方向与参考方向 D 的夹角（`cos` 映射到 0..1，`rev_angle_rad=0.725` 对应 cos≈0.749），`turnHold` 0.12 s 衰减峰值保持；`brake` = 速度下降率，`brakeHold` 同样保持；`k13 = turnHold × brakeHold` 限 0..1；`hr = 0.5·k13²`。
- 单看速度阈值会把慢速跟手也杀掉；单看减速会把普通停手误判为回弹。两者同时成立（甩枪尽头：方向变了 + 速度在掉）才是回弹的开始 —— 所以用乘积、再平方（更尖锐）。
- 反向/过零点还会额外把 `rawx=1, hystx=1`（见下）。

## 3. 反向检测两套（为什么有三层开关）

- **符号突变**（`FAAL_SIGN_CHANGE_THR`，默认 1.0 dps/ms）：`|Δyaw|/step_ms > thr` 且方向翻转 → 强制 raw=1。捕捉大的 180° 突变。
- **矢量反转**（`FAAL_ENABLE_VECTOR_REVERSAL=1`）：当前向量与参考向量 D 的夹角 cos < `revCos`（`rev_angle_rad=0.725`）且 `|sinθ| > revMag`（sign 开着时）→ 强制 raw=1；sign 关着时（thr=0）改用速度比 `mag > revMag·|D|` 作门，并参考 `rev_freeze_dps`。
- `rev_freeze_dps=120`：sign_thr=0 时，若参考速度 ≤120 dps，这个触发**只压 hyst、不 arm 冻结窗**（低速小抖动不该冻 24 ms）。
- 启动保护：前 50 步（`nStep ≤ 50`）只许压、不许 arm 冻结（`arm=0`）。
- 参考向量 D 以 `smooth_time=7.5 ms` 做低通追随（α = 1−exp(−step/τ)）。

## 4. 冻结窗：为什么是 24 ms、0.1、83.3 ms 回收

- 触发时 `frz = freeze_ms=24 ms`；期间 `hyst` 若还高（> `suppress_thr=0.55`）且触发仍成立会续期（`frz = frzWire`）。
- `freeze_mul=0.1`：冻结窗内再乘 0.1（只剩 10%）。
- `freeze_rec_ms=83.33`：触发后冻结时钟从 83.3 ms 起按线性**回收**（不是 24 ms 后突然消失）—— 冻结是缓出的。
- `freeze_in_ms=0`：不启用两段包络（若开启，进入时用平方渐入）。
- `suppress_thr=0.55`：hyst 跌破它才不再续期。

## 5. payback 账本：被压掉的角速度要还回来

- 记账：`led += (in − out)·dt`，每轴独立，clamp ±`led_max_deg=0.8°`。
- 还账：smoothstep 窗口 `s(p)=3p²−2p³`，窗口长 `2×pay_lin_ms = 150 ms`（∫s = 0.5 → 面积与被常速窗口等价），速率 `cap = min(pay_max_dps·s(p), |led|/window_left)`；只有当 `sign(led)==sign(in)` 且 `|in| ≥ pay_gate_dps=2.0` 时才补，且永不超过欠额（`|led|/window_left` 让它随欠额归零）。
- 不补时 `led *= 1 − dt/pay_tau`（τ=250 ms 泄漏）。
- 为什么要补：抑制把一个小角度“吞掉”了，不补的话微调会有惯性/欠量；补回只做在真实输入方向一致且够快时，避免把抖动放大。
- 为什么是限速 + 面积守恒：补回不能超过 `pay_max_dps=1.0`，否则手感会“弹回来”。

## 6. pitch One Euro（只做垂直轴）

- 只对 pitch 输出做 One Euro：`min_cutoff=10 Hz`、`beta=0.02`、`dcutoff=1 Hz`（去直流）。
- 为什么只 pitch：水平（yaw）的微动是人主动瞄准最宝贵的部分，不能平滑；垂直轴的慢漂更影响准星稳定。One Euro 低速时重平滑、快速时几乎直通（β·|dx| 抬高 cutoff）。

## 7. 判官流（「放大镜」/重播）——为什么触发更多

- 每 **5 ms** 取一次当前真实样本压入 3 槽 ring；ring 满 3 槽后把窗口按 **新→旧** 推 3 行（`[n, n-1, n-2]`）进 pend；每调用最多出 1 行、`tr` 节流 1.667 ms/行（≈600 行/s）、`pend≤9`、`tr≤4 ms`。
- 它把同一份数据看几遍：数值上显示为「一步之差」的 RMS 从 base 2.25 → delay1 8.99 → d1rev 16.80；方向翻转率 8% → 66% → 62%。于是符号突变/矢量反转/停止分被更频繁地触发：抑制 36.95%（base）→ 44.02%（delay1）→ 49.39%（d1rev）；窗数 84 → 129 → 188。
- 为什么新→旧：最新的样本先被检测核看到 → 判断滞后最小（p50 3.0 ms for d1rev vs 28 ms for 旧→新 delay1）。
- 它不是平滑（不是低通）：5 ms 平均才是低通——我们没用。
- 每 5 ms take 一次的快照量化（200 快照/s）意味着判官的时间分辨率是 5 ms；源采样率再高，判官也只看快照。

## 8. 为什么拆成侧链（数据流 vs 判官流）

- 旧 delay1rev：把重播流当数据输出（600 行/s、33.7% 重复值）。数据被降采样/重排，有排队。
- 侧链：判官只产出每轴增益 `gain=(1−hyst)×freeze`（`this.G`，ZOH）；**真实 1000 Hz 样本原样直通**，逐行乘它以真实 dt 做 payback 与 pitch One Euro。
- 实测：输出行 = 输入行（63,206 = 63,206），99.4% 行逐行变化；`Δin↔Δout` 互相关峰值在 **lag 0**（0.552 vs lag1 0.331）→ 数据零延迟；判官的判断/增益变化滞后 0–5 ms（不是数据延迟）。

## 9. 为什么有 ops 预算 / max_steps=1

- MotionStudio 的 Rhai 每次调用最多 4096 ops；超了该滤波器**永久旁路**（输出=原值）。
- 内部 1 ms 步进时钟，`max_steps=1`，`big = acc > (maxSteps−steps+1)·1 ms` 分支：超过步长的 acc 一步吃掉，守恒时间。
- 实测和 `ray_sync`(corr=2) 同开：max 3840 / 4096（余 ~6%）。所以不要再叠别的脚本。

## 10. 三层参数为什么只差两个开关

- base：sign + vector 都开（默认值）；`FAAL_SIGN_CHANGE_THR=1.0`、`ENABLE_VECTOR_REVERSAL=1`。
- ads（开镜层）：`SIGN_CHANGE_THR=0` —— 开镜时转向慢、幅度小，符号检测（1°/ms）太敏感会乱触发；只留矢量反转（更几何）。
- fire（开火层）：再把 `ENABLE_VECTOR_REVERSAL=0` → 两套检测都关 → arm 永不置位 → 基本等同直通（只留 hyst 残余）——开火瞬间不压枪。

## 11. 已知限制（未验证）

- ops 余量 ~6%，长时/更多动作可能被旁路。
- 250 Hz 单样本输入时每调用 ≤1 行判官 → 判官被调用率拖慢（0.42×），仅初步（91.19% vs NS 87.98%）。
- 5 ms 墙钟、`components>2` 的 roll 分支、NaN 注入、超长运行未专门验证。
