# FAAL side-chain in MotionStudio

**一个 Rhai 脚本 + 三份参数。** 跑在 MotionStudio 的自定义运动滤波器里（`before_builtin` 阶段）。

## 装

1. 配置 → 体感（gyro）→ 自定义滤波 → 添加。
2. 阶段：`before_builtin`。把 `faal_sidechain.rhai` 全文件贴入脚本框。
3. **基础层：`params` 留空**（`{}`，等价于 `params/faal_sidechain-base.json` 的空对象）——脚本内置的默认值就是基础层的 24 项。
4. 开镜层（layer）与开火层（layer）同样添加这个脚本：开镜层 `params` 只填 `{"FAAL_SIGN_CHANGE_THR": 0}`，开火层只填 `{"FAAL_SIGN_CHANGE_THR": 0, "FAAL_ENABLE_VECTOR_REVERSAL": 0}`；层用扳机激活（示例 profile：`left_trigger` / `right_trigger`，hold，阈值 0.5，回差 0.1）。
5. filter 在 profile 中 `requires_accel = true`；三层都 `enabled = true`。

`params/faal_sidechain-MANIFEST.json` 是同一份信息的清单（带 sha256 / stage / filter_id），方便脚本化导入。

## 三层 = 默认 + 两个开关

| 参数 | base（= 脚本默认） | ads（开镜层） | fire（开火层） |
|---|---|---|---|
| `FAAL_SIGN_CHANGE_THR` | 1.0（默认） | **0（覆盖）** | **0（覆盖）** |
| `FAAL_ENABLE_VECTOR_REVERSAL` | 1.0（默认） | 1.0（默认） | **0（覆盖）** |
| 其余 22 项 | 默认 | 默认 | 默认 |

- base：符号检测（阈值 1.0）+ 矢量反转，两套都开。
- ads：符号检测关（阈 0 = 只用矢量反转的 `|v|` 比值门），矢量反转开，`rev_freeze_dps = 120`。
- fire：两套检测都关（`sign_thr=0`、`rev_on=0`）→ 不 arm 冻结窗 → 基本等同直通（只留 hyst 的残余）。

## 参数含义

见仓库根 README 的「参数表」；脚本头部的注释（`faal_sidechain.rhai` 顶部）也有各参数的名字与来历。

## 约束（重要）

- **ops 预算**：Rhai 脚本每次调用有 4096 次操作的上限；超了引擎会把这个滤波器旁路（输出 = 原值，等于没有 FAAL）。
  实测（同链还开着 `ray_sync` corr=2）：单滤波器（sidechain）max **3840**，余 ~256（6%）。不要再往同一个 `before_builtin` 阶段叠很多别的脚本。
- 需要 `dt` 可信（`timestamp_source = host` 或传感器的 batched 时间戳，都按样本时间处理）。
- 判官流对源数据率有假设：每调用最多出 1 行判官（≈600 行/s @ 890 调用/s）。250 Hz 单样本的输入会让判官被调用率拖慢（0.42×），此时结果仅供参考。

## 注意（给后来者）

脚本 sha256 `af46d764…35b2`（32,541 B，≤ 32,768 上限）。2026-12-17 验证：新脚本 + 空 params 与 旧脚本 + 24 项 base params 的 14,791 行输出逐行相同。
