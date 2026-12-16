# FAAL Filter

**Frame-rate Adaptive Attenuation Layer** — 为陀螺仪输入设计的去抖与反向抑制滤波器

> 当前版本（2026-12-17）：**侧链版** —— 判官流只产出增益，真实 1000 Hz 数据流原样直通。
> 本文是当前仓库的 README；更细的「为什么」在 [docs/algorithm.md](docs/algorithm.md)，实测与设计在 [docs/sidechain.md](docs/sidechain.md)，参数表在 [docs/params.md](docs/params.md)。

---

## 💡 开发初衷：从《斯普拉遁》说起

作为一个热衷于在 PC 端折腾陀螺仪玩 FPS 的玩家，我一直在寻找完美的防抖方案。但我发现，现有的主流防抖算法基本都是走死板的“传统信号处理”套路，它们**忽略了一个事实：人是人，人是有生理缺陷的。** 

你不能要求一个在紧张对枪中的人保持手部绝对稳定，这太反人类了。传统的低通滤波器只能逼着玩家在“高延迟”和“剧烈抖动”之间二选一。

直到我玩了《斯普拉遁》（Splatoon），我观察到了它极其**人性化**的处理方式：
1. **动态震荡抑制**：当你因为紧张而手部震荡时，它会极其强烈地压制准星移动。
2. **甩枪余韵处理**：甩枪结束后的回弹被很好地抑制，手感就像**非牛顿流体**——你越用力甩，它越稳定。
3. **场景自适应**：它会根据使用场景动态调节，比如腰射近战时强防抖，狙击开镜时微防抖，甚至扣下扳机那一刻会瞬间去掉防抖。

我萌生了在 PC 端复现这种手感的想法。值得一提的是，经过无数次的逆向体验，我发现它**绝不是**通过传统的信号处理手法实现的——我试了大量的常规算法，只能在防抖和延迟之间痛苦权衡。它更像是一种**“增益缩放”**：滤波器直接作用于灵敏度缩放后的效果，所以手感上几乎没有延迟。

带着这个猜想，我开始和 AI 不断探讨、经历无数次迭代，终于打磨出了现在这个像样的实现——**FAAL**。

---

## 📄 许可与归属

- **作者**：chen331269
- **许可**：[MIT](LICENSE) —— 可自由使用、修改、再发布，保留版权声明与许可文本即可
- **来源与协作**：FAAL 的构想、方向与全部实机验证由作者主导；具体算法推导与代码由作者在 AI 辅助下完成（迭代过程中记录在配套的工作区里）。文中关于《斯普拉遁》手感的描述来自个人观察与逆向结论，**不含任天堂的任何代码**
- **第三方**：本仓库当前不包含第三方代码。若你的衍生作品引入了其他开源项目（例如 freeinput 的射线空间算法，MIT），请自行保留其版权声明

---

## 它现在是什么（一句话）

FAAL 不做平滑、不做低通。它把每个陀螺样本乘上一个 0..1 的**抑制增益**：

```
out = in × (1 − hyst) × freeze_mult
```

**侧链版**把这件事拆成两条流：**判官流**（每 5 ms 取快照，3 槽窗口新→旧重播，喂 FAAL 检测核）**只产出每轴增益**；**数据流**是真实 1000 Hz 样本原样直通，逐行乘「最新判官增益」（零阶保持），补回账本（payback）与 pitch One Euro 都按**真实 dt** 算。→ 判官的判断滞后 0–5 ms，但**数据零延迟**。

## 处理流程

```
真实陀螺样本（1000 Hz，每个样本调用一次）
        │
        ├────────────────────────────┐
        ▼                            ▼
   【判官流】                     【数据流】
   每 5 ms 取一次当前快照           真实样本 × 最新 held gain（逐轴 ZOH；z / roll 不动）
   压入 3 槽 ring                        │
   ring 满 → 按 新→旧 推 3 行            ├─ payback 账本：led += (in−out)·dt（±0.8°）
   1.667 ms/行 ≈ 600 行/s，              │   窗口 2×75 ms 的 smoothstep 补回，限速 1°/s，
   每调用最多 1 行，tr 节流 4 ms，       │   |in|≥2°/s 且方向一致才补，不补时按 τ=250 ms 泄漏
   pend ≤ 9                              ├─ pitch One Euro（10 Hz / β 0.02 / dc 1 Hz）
        │                                │
        ▼                                │
   ramp13 检测核（无 payback/OneEuro）   │
   ① 停止分 = turnHold × brakeHold → hr = 0.5·k13²
   ② 符号突变：|Δ|/(step_ms) > sign_thr
   ③ 矢量反转：夹角 cos < revCos 且 (|sinθ|>rev_mag 或 |v|>rev_mag·|D|)
   ④ hyst 追 raw：升 2.9 ms / 落 28 ms
   ⑤ freeze 窗：24 ms（续期），× freeze_mul=0.1，83.3 ms 线性回收
   ⑥ 只导出：gain_yaw = (1−hyst_x)·freeze_x；gain_pitch = …
        │
        └──► this.G = [g_yaw, g_pitch, frz_yaw, frz_pitch] ──► 数据流
```

- 判官输入里的 `sample.components > 2`（3D）时用 `yaw=z、roll=x`；2D 时 `yaw=x、pitch=y`。
- 每轴状态 `[peak, freeze 时钟, hyst, lastSign]`；参考向量 `D` 以 7.5 ms 低通追随。
- 启动头 50 步（nStep≤50）只压不 arm 冻结窗；非有限输入时回到中性增益。

## 文件

| 路径 | 内容 |
|---|---|
| `hosts/motionstudio/faal_sidechain.rhai` | **主脚本**（Rhai，`before_builtin` 阶段）。32,529 B，sha256 `a4d34f26a110b76a6434c46510bc29462ea9cb06c8bb2653bff07d44826490bc`。**默认值 = 基础层** |
| `hosts/motionstudio/params/faal_sidechain-base.json` | 基础层：`{}`（留空 = 脚本默认） |
| `hosts/motionstudio/params/faal_sidechain-ads.json` | 开镜层：`{"FAAL_SIGN_CHANGE_THR": 0}` |
| `hosts/motionstudio/params/faal_sidechain-fire.json` | 开火层：`{"FAAL_SIGN_CHANGE_THR": 0, "FAAL_ENABLE_VECTOR_REVERSAL": 0}` |
| `hosts/motionstudio/params/faal_sidechain-MANIFEST.json` | 三层 + sha256 + stage 的清单 |
| `hosts/motionstudio/README.md` | 安装、三层怎么填、ops 约束 |
| `faal.h` | **C99 单头库**（同算法同默认值，接别的程序用） |
| `examples/faal_example.c` | C 库最小示例 |
| `docs/algorithm.md` | **为什么**：每个阶段为何这样处理、整个流程为何这样运转 |
| `docs/params.md` | 24 个参数：默认值（=base）、含义、FaalParams 字段对应 |
| `docs/sidechain.md` | 设计细节 + 实测数据 + 风险 |
| `hosts/motionstudio/faal_ps_world_v1.rhai` | 旧的 3D（world-space）脚本，仅保留（未跟进新参数） |

## 快速上手（MotionStudio）

1. 配置 → 体感 → 自定义滤波 → 添加。
2. 阶段选 **`before_builtin`**，把 `faal_sidechain.rhai` 整个文件贴入（api_version 1）。
3. **基础层：params 留空**（`{}`）—— 脚本内置默认值就是基础层的 24 项。
4. 开镜层、开火层各加同一个脚本一份：开镜层 params 只填 `{"FAAL_SIGN_CHANGE_THR": 0}`；开火层再填 `{"FAAL_ENABLE_VECTOR_REVERSAL": 0}`。层用扳机激活（示例：`left_trigger` / `right_trigger`，hold，阈值 0.5，回差 0.1）。
5. filter 在 profile 中 `requires_accel = true`，三层 `enabled = true`。

**三层为什么只差这两个开关**：base 两套反向检测都开；ads（开镜）符号检测太敏感 → 只留矢量反转；fire（开火）两套都关 → 不 arm 冻结窗 → 近似直通（只留 hyst 残余）。

完整 24 项参数见 [docs/params.md](docs/params.md)。

## C 库（faal.h，C99 单头）

```c
#include "faal.h"

Faal f; FaalParams p;
faal_defaults(&p);              /* = 基础层 */
/* 开镜层只改这个: */  p.sign_thr = 0.0;   /* FAAL_SIGN_CHANGE_THR */
/* 开火层再改这个:   */  p.rev_on   = 0.0;   /* FAAL_ENABLE_VECTOR_REVERSAL */
faal_init(&f, &p);

double v[3] = { yaw_dps, pitch_dps, 0.0 };   /* components=2: {yaw,pitch,_}; =3: {roll,pitch,yaw} */
faal_process(&f, v, 2, dt_seconds);           /* 每个真实样本调用一次，原地写回 v */
```

- 纯 C99，只依赖 `math.h` / `string.h` / `stdlib.h`；无全局状态；内部 `double`（对应 Rhai f64）
- `faal_process` = 一个真实样本；判官流（5 ms 快照 → 3 槽新→旧重播 → 每调用 ≤1 行）+ 数据流全在里面；`faal_reset` 清状态
- 示例见 `examples/faal_example.c`。**验证**：`faal_in_tuned.txt` 14,791 行 1 kHz 回放上，C 版逐行输出与 Rhai 侧链 dump **6 位小数完全相同（最大差 0）**

## 实测（2026-12-16/17，DS4 1000 Hz）

| 项 | sidechain | 对照（旧 delay1rev） |
|---|---|---|
| 离线 tuned 14,791 行：抑制 / 窗数 / p50 | **49.30%** / 87 / 47.0 ms | 49.39% / 188 / 3.0（base 36.95% / 84） |
| 真机 70.1 s（63,206 行，892 行/s）：抑制 / 窗 / bypassed | **66.30%** / 169 / 0 | 68.09% / 274 / 0（base 被旁路） |
| 数据保留：输出行 = 输入行、逐行变化 | 63,206 = 63,206、**99.4%** | 33.7% 行是重复值（600 行/s 重播） |
| 数据延迟：Δin↔Δout 互相关峰值 | **lag 0**（0.552；lag1 0.331） | 不对齐 |
| ops / 4096 | sidechain **单开：mean 1171.8 / p50 1435 / p95 1623 / max 1788**（≈44%）。与 ray_sync(corr=2，单开 max 2059) 同开：**max 3840**，余 256（~6%） | — |

- 增益判断滞后 0–5 ms（不是数据延迟）；判官只看 5 ms 快照（200/s）。
- 250 Hz 单样本输入 vs 正版 NS 3 样本：sidechain 91.19% vs 87.98%（同区间，但 250 Hz 时判官被调用率拖慢到 0.42×，仅初步）。

## 为什么（摘要，详见 docs/algorithm.md）

- **不平滑只给增益**：平滑必然带延迟；FAAL 只在发生抖动/回弹/反向时压增益，其余原样放行。
- **hyst 快升 2.9 ms、慢落 28 ms**：立刻压住，慢慢放开。
- **停止分 = 转向 × 减速（再平方）**：只有「甩枪尽头」两者同时成立才强抑制；单看速度会杀掉慢速跟手，单看减速会误杀普通停手。
- **两套反向检测**：符号突变管 180° 大突变；矢量反转管角度变化（几何）。`rev_freeze_dps=120` 让低速触发只压不 arm 冻结窗（防静止噪声误冻）。
- **freeze 24 ms ×0.1、83.3 ms 线性回收**：触发后深压一小段，缓出。
- **payback 账本**：被吞掉的角量之后还回来（面积守恒，2×75 ms smoothstep，限速 1°/s，|in|≥2°/s 才补），避免微调有惯性。
- **平滑只给垂直（pitch）上 One Euro**：主流游戏里「速度不变、只改方向」的变向几乎都在**水平**方向——水平对延迟要求极高，不能平滑；垂直很少有这种变向、没那么吃延迟，但**视觉稳定**很重要（上下慢漂/微颤）。所以只对垂直单独做 One Euro（慢时重平滑、快时几乎直通）。
- **判官流「放大镜」重播**：把同一份数据看几遍 → 方向翻转率 8%→62%，触发更多：抑制 base 36.95% → delay1 44.02% → d1rev 49.39%。**不是平滑**（5 ms 平均才是低通，没用）；新→旧重播让最新样本最先被看到（判断滞后 3 ms 级）。
- **侧链**：旧 d1rev 把重播流当数据（600 行/s、33.7% 重复、降采样）；侧链让真实 1000 Hz 原样直通，只乘判官增益 → 数据零延迟、逐行保留。

## 版本与已知限制

- 旧版本（`faal_B_*`、`faal_ramp6`、`faal_v19bramp13`、旧 v4 C 库、`reference/`）已从仓库移除，需要可翻 Git 历史。保留了一份旧 3D 脚本 `faal_ps_world_v1.rhai`。
- **ops**：sidechain 单开 max 1788/4096（~44%）；和 ray_sync(corr=2，max 2059) 同开时 max 3840，余 ~6%。同一个 `before_builtin` 阶段不要再叠很多别的脚本；超过 4096 该滤波器会被引擎旁路（输出=原值）。
- 250 Hz 单样本设备下判官被调用率拖慢（0.42×），仅初步结论。
- 长时、更多动作、5 ms 墙钟、`components>2` 的 roll 分支、NaN 注入未专门验证。

## 许可

MIT，见 [LICENSE](LICENSE)。Copyright (c) 2026 chen331269
