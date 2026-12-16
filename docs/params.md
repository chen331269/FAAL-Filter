# FAAL 侧链版 参数表

> 默认值 = 基础层（base）。开镜层（ads）只覆盖 `FAAL_SIGN_CHANGE_THR=0`；开火层（fire）再覆盖 `FAAL_ENABLE_VECTOR_REVERSAL=0`。
> C 库（faal.h）的 `FaalParams` 字段一一对应：`rise`=FAAL_HYST_RISE_TIME、`fall`=FAAL_HYST_FALL_TIME、`peak_decay`=FAAL_PEAK_DECAY_TIME、`freeze`=FAAL_FREEZE_DURATION_SEC、`suppress_thr`、`freeze_mul`、`smooth_time`=FAAL_SMOOTH_TIME_SEC、`rev_on`=FAAL_ENABLE_VECTOR_REVERSAL、`rev_angle_rad`=FAAL_DIR_CHANGE_ANGLE_RAD、`rev_mag`=FAAL_DIR_CHANGE_MAG_RATIO、`rev_freeze_dps`、`sign_thr`=FAAL_SIGN_CHANGE_THR、`report`、`max_steps`、`led_max_deg`、`pay_tau`、`pay_max_dps`、`pay_gate_dps`、`freeze_rec`、`freeze_in`、`pay_lin`、`oe_on`、`y_min_cutoff_hz`、`y_beta`、`y_dcutoff_hz`、`peak_min`、`fall_fast`。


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

