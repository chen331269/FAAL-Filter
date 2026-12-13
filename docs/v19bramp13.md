# FAAL 冻结快照：v19bramp13（2026-12-11）

> 关键词: FAAL 冻结, v19bramp13, 三层参数, 开火层, 漂移检查, 台架复跑

**冻结人**：lead（主持）｜**冻结时点**：2026-12-11 10:5x｜**依据**：用户「这个 FAAL 现在的版本参数很妙，可以固定一下」

本目录是**只读基线**。要改参数请新开目录（`frozen/<日期>-<版本>/`），不要就地修改——就地改会让所有引用它的台架跑数失去可比性。

## 1. 冻的是什么

| 项 | 值 |
|---|---|
| 生效 profile | `%APPDATA%\io.hotuns.motionstudio\profiles\99ae1455-43be-4f6c-9e53-59c91fb01c61.toml`（193,386 B） |
| 脚本 | `faal_v19bramp13.rhai`（本目录，**引擎实际看到的字节，LF**），sha256 `d1fcd105e2ef0f43ee8ddcf293e2f654b7417561c1d1b28f9a02e68d5c4b96b3`，30,785 B / 627 行 |
| 磁盘同名副本 | `../faal_ramp13.rhai`（31,412 B，CRLF）——**内容逐字相同**（diff 0 处，差值 627 B = 627 行 × 1 字节） |
| 三层 | 基础层 / 开镜层（`left_trigger` hold 0.5）/ 开火层（`right_trigger` hold 0.5），**三处嵌同一份脚本**，各 24 项参数 |
| 参数文件 | `params-base.json` / `params-ads.json` / `params-fire.json` |
| 校验方式 | `python freeze_faal.py --check` → 退出码 0 = 无漂移 |

> 三处都还有一个**同名旧 `faal`（enabled=false）** 与一个 `自定义滤波`（enabled=true，`ray_space_aim_v2`）。本快照只冻 FAAL；`自定义滤波` 另属一个滤波器。

## 2. 三层参数差异（全 24 项里只有这两项不同）

| 参数 | 基础层 | 开镜层 | 开火层 |
|---|---|---|---|
| `FAAL_ENABLE_VECTOR_REVERSAL` | 1 | 1 | **0** |
| `FAAL_SIGN_CHANGE_THR` | 1 | 0 | **0** |

其余 22 项三层相同：`FAAL_DIR_CHANGE_ANGLE_RAD 0.725` / `FAAL_DIR_CHANGE_MAG_RATIO 0` / `FAAL_FREEZE_DURATION_SEC 0.024` / `FAAL_HYST_FALL_TIME 0.028` / `FAAL_HYST_RISE_TIME 0.0029` / `FAAL_PEAK_DECAY_TIME 0.065` / `FAAL_SMOOTH_TIME_SEC 0.0075` / `freeze_in_ms` / `freeze_mul 0.1` / `freeze_rec_ms` / `led_max_deg` / `max_steps 1` / `oe_on` / `pay_gate_dps 2` / `pay_lin_ms 75` / `pay_max_dps 1` / `report_ms 0` / `rev_freeze_dps 90` / `suppress_thr` / `y_beta` / `y_dcutoff_hz` / `y_min_cutoff_hz`。

**读法**：开火层两个检测器都关（矢量反转关、过零阈 0），按脚本逻辑 `arm` 永不置位 → 冻结窗不武装 → 无补回。台架待验证：开火层是否等价于直通。

## 3. 怎么复跑

```powershell
$bench = "<workspace>\exec\lanes\maker\work\faal-axissplit\target\release\axissplit-bench.exe"
$dir   = "<workspace>\exec\30-tools\faal-rhai\frozen\20261211-faal-v19bramp13"
$sha   = (Get-FileHash "$dir\faal_v19bramp13.rhai" -Algorithm SHA256).Hash.ToLower()

& $bench synthetic --script "$dir\faal_v19bramp13.rhai" --params "$dir\params-base.json" `
  --out-dir "<workspace>\exec\lanes\maker\work\faal-axissplit\out\frozen-base" `
  --baseline "<workspace>\exec\lanes\maker\work\faal-axissplit\out\frozen-base\baseline.json" `
  --script-sha256 $sha --label "frozen v19bramp13 base"
```

`--params` 换 `params-ads.json` / `params-fire.json`、`--out-dir` 换对应目录即得另两层。台架 5 组合成信号与指标定义见 `exec/lanes/maker/work/faal-axissplit/README.md` §3–§5。

## 4. 纪律

- 本目录**只读**；改参数 = 新建 `frozen/<日期>-<版本>/`，并在 `MANIFEST.json` 里换 profile 哈希。
- 冻结不改变在用 profile：`freeze_faal.py` 只读 profile，不写回（脚本内无写 profile 路径）。
- 若 `--check` 报 DRIFT：说明用户改了 profile（参数、切层、换脚本），**旧快照仍然有效**，但台架数不再代表当前手感——先记一条，再决定是否新开快照。

## 5. 台架出数前的必查项（2026-12-11 两次踩到）

台架的 rhai 实例有 **5 ms/样本**预算，超了就被引擎**永久旁路**（直通），而指标 JSON 里：

- `bypassed: true` 是唯一可靠信号；`error` 只在 step/const/rev 场景采，**noise / flick 中招时 `error=null`**，从指标本身看不出来；
- 被旁路的 run 会产出「抖动 = 输入 RMS、阶跃 0 ms、过冲 0」这种**看起来最漂亮**的假数字。

本轮实测中招率：工匠 24 次调用 **15 次**被旁路（62.5%），验算师 11 次 **7 次**（共享机满负载）。所以：

> **任何读数先验 `bypassed=false`，否则整组作废重跑**；报数时把 `bypassed` 与脚本 sha 一起写进报告。

