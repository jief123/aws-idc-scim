# 方案A · IDC 订阅变更执行器 —— 使用手册

把"方案A 平台侧自动优化"中**修改 IDC（AWS Identity Center）组成员**这一环节落地的脚本集。
三个脚本基于既有 `scim_cli.py` 原子命令完成 **铺底 / 每日加组 / 月底清空高级组**；
每个用户↔组的原子变更都写一条 JSONL 日志，失败自动重试，每个流程结束必出全量快照。

> **范围边界**：本工具只接受"该把谁加进哪个组"的清单（铺底/清理无需清单），**只动组成员关系**。
> 用量计算、升级阈值决策、账单对账、月度报告、24h 传播间隔判断 **均不在本工具范围**，由上游系统/排期负责。

---

## 1. 前置条件

| 依赖 | 说明 |
|------|------|
| `python3` | 运行 `scim_cli.py` |
| `scim_cli.py` | 项目根，已含 `group add-member/remove-member --by-id` |
| `scim-config.json` | 项目根，含 `scim_endpoint` 与 `scim_token`（**含密钥，勿入库**） |
| `jq` | JSON 处理（macOS：`brew install jq`） |
| `awk` / `bash 3.2+` | macOS 自带 |

自检：
```bash
python3 scim_cli.py group list   # 能列出 IDC 组即代表配置可用
jq --version && awk --version | head -1
```

## 2. 配置 `tiers.json`

层级符号名 → IDC 真实组名的映射。**组名或档位变动，只改这一个文件**。

```json
{
  "baseline_group": "aws-global-kiro-pro",
  "tiers": {
    "proplus": "aws-global-kiro-proplus",
    "promax":  "aws-global-kiro-promax",
    "power":   "aws-global-kiro-power"
  }
}
```

- `baseline_group`：保底组（Pro），**永不被清理**。
- `tiers`：高级档位组；计划文件里的 `level` 必须是这里的 key（如 `proplus`/`promax`/`power`）。

## 3. 输入：计划文件（plan.csv）

仅"每日加组"流程需要。必须含 `userId` 和 `level` 两列（多余列忽略，列顺序不限）：

```csv
userId,level
904418a0-c031-7000-c5b2-abcdef000001,power
512c77b1-2a82-4081-12f7-abcdef000002,promax
```

- `userId`：IDC 用户 ID（执行主键，CLI 用 `--by-id` 直传，不做名字解析）。
- `level`：必须命中 `tiers.json` 的 key；命中不到记 `failed`（`unknown_level_or_group_missing`）。
- **铺底**和**清理**流程**不需要**任何清单。

## 4. 三个流程

### 流程 0 · 首次铺底（一次性）
把 IDC 全部用户加入保底组。已在 Pro 的自动 `skipped`（幂等）。
```bash
bash cost-opt/seed_baseline.sh
```
纯 CLI 的核心命令（前后各 export 一次留底）：
```bash
python3 scim_cli.py group export -o before.csv          # 前：留底
python3 scim_cli.py group add-member aws-global-kiro-pro <userName>   # 对每个用户执行
python3 scim_cli.py group export -o after.csv           # 后：核对
```

### 流程 1 · 每日加组（月初 ~ 月底前）
按计划把用户**追加**到高级组。整月**只 add 不删**；已在目标组的自动 `skipped`。
```bash
bash cost-opt/append_upgrades.sh path/to/plan.csv
```
纯 CLI 的核心命令（前后各 export 一次留底）：
```bash
python3 scim_cli.py group export -o before.csv          # 前：留底
python3 scim_cli.py group add-member aws-global-kiro-power <userName>   # 把用户加到对应档位组
python3 scim_cli.py group export -o after.csv           # 后：核对
```

### 流程 2 · 月底清空高级组
把 `tiers.json` 中 `.tiers` 下所有高级组**整组成员清空**；保底组不动 → 所有人回落到只剩 Pro。无需清单。
```bash
bash cost-opt/clear_high_tiers.sh
```
纯 CLI 的核心命令（前后各 export 一次留底）：
```bash
python3 scim_cli.py group export -o before.csv          # 前：留底，也是成员名单来源
python3 scim_cli.py group list-members aws-global-kiro-power            # 看某组当前成员
python3 scim_cli.py group remove-member aws-global-kiro-power <userName>  # 对每个成员执行
python3 scim_cli.py group export -o after.csv           # 后：核对（高级组应为空）
```

> 组名用 displayName 即可，CLI 会自动查 ID；批量脚本里想跳过查找可加 `--by-id` 用 groupId/userId。
> **每个流程前后都要 export**：前置 export 既是输入（用户/成员清单）也是操作前留底，后置 export 用于核对和审计。脚本已自动做这两次 export，手工用 CLI 时记得自己补上。

## 5. 输出产物

每次运行都在 `cost-opt/` 下生成（`<flow>` ∈ `seed_baseline`/`append_upgrades`/`clear_high_tiers`，`<ts>` 为 UTC 时间戳）：

```
journals/<flow>_<ts>.jsonl          # 原子操作日志（每行一条）
journals/<flow>_<ts>.summary.json   # 汇总：total/success/skipped/failed
snapshots/<flow>_<ts>__before.csv   # 操作前全量快照
snapshots/<flow>_<ts>__after.csv    # 操作后全量快照（必出）
```

### journal 单行字段

```json
{"ts":"2026-06-23T13:50:00Z","flow":"append_upgrades","op":"add",
 "group":"aws-global-kiro-power","groupId":"a1b2-...","userId":"904418a0-...",
 "userName":"alice@example.com","level":"power","status":"success",
 "attempts":1,"httpStatus":204,"exceptionRequestId":null,"error":null}
```

| 字段 | 含义 |
|------|------|
| `status` | `success` / `skipped` / `failed` |
| `attempts` | 实际尝试次数（含首次） |
| `httpStatus` | 成功 204；失败时为响应码或 `null`（连接级失败如超时无响应码） |
| `exceptionRequestId` | 服务端返回的请求 ID（便于对账/提单），无则 `null` |
| `error` | 失败原因；`success`/`skipped` 为 `null`（`skipped` 的原因放在 error 位，如 `already_member`） |

### 快照 CSV 格式
表头 `userName,userId,group`，**每个成员关系一行**；用户不属任何组则 `group` 列为空。

## 6. 失败处理与重试

**自动重试**：每个原子操作失败后按指数退避（`0.5·2^(n-1) + 抖动`）重试，默认共 3 次尝试（首次 + `ACO_RETRIES=2`）。仍失败才记 `failed`。

**手动补偿**（流程结束后，针对 `failed` 行重跑）：
```bash
J=cost-opt/journals/append_upgrades_<ts>.jsonl

# 1) 看失败明细
jq -c 'select(.status=="failed")' "$J"

# 2) 生成重试清单（注意补回表头）
{ echo "userId,level"; \
  jq -r 'select(.status=="failed") | "\(.userId),\(.level)"' "$J"; } > retry.csv

# 3) 用同一脚本重跑
bash cost-opt/append_upgrades.sh retry.csv
```
> 实测：5 条瞬时网络超时失败经此流程重跑后 5/5 成功（见 `LIVE_TEST_REPORT.md`）。

## 7. 退出码与失败语义（重要）

**核心约定：任何重试用尽仍无法成功的错误 → 程序非零退出，绝不返回 0。**

| 码 | 含义 |
|----|------|
| `0` | 全部 success/skipped，且全量导出无任何用户反查失败 |
| `1` | 存在重试后仍失败的情况：① ≥1 条原子操作 `failed`；或 ② `group export` 个别用户反查重试用尽仍失败；或 ③ clear 时配置的高级组无法解析 groupId |
| `2` | 先决条件失败（缺 jq/config/tiers.json 等，未执行任何变更） |

行为细节：
- **批量语义（process-all-then-fail）**：单条原子操作失败**不**中断整批；继续处理完所有条目、每条失败都记 journal，流程结束统一以退出码 1 报错。便于一次拿到完整失败清单再按第 6 节重试。
- **前置快照导出失败 = 立即硬退出**：若**操作前**的全量导出有用户反查在重试后仍失败，则判定快照不完整，**立即终止、退出码 1、不在脏数据上执行任何变更**；此时只产出 `__before.csv`（部分）与一份带 `"fatal":"export_before_failed"` 的 summary，**不产出** `__after.csv`（这是"必出 after 快照"不变量的唯一例外）。
- **收尾快照导出失败**：变更已执行完，仍写 summary 并把退出码置为 1（导出错误属未恢复失败）。
- 失败行的错误信息已规整：网络/TLS/超时类异常会被兜底成简洁的 `✗ <类型>: <消息>`，不再把整段 Python traceback 灌进 journal。

## 8. 环境变量

| 变量 | 默认 | 说明 |
|------|------|------|
| `ACO_PYTHON` | `python3` | Python 解释器 |
| `ACO_CLI` | `<repo>/scim_cli.py` | CLI 路径 |
| `ACO_RETRIES` | `2` | 失败重试次数（不含首次） |
| `ACO_TIERS_JSON` | `cost-opt/tiers.json` | tiers 配置路径（测试/多环境可覆盖） |
| `ACO_OUT_DIR` | `cost-opt/`（库所在目录） | journal/snapshot 输出根目录；测试用它隔离到 `tests/.work`，避免污染真实产物 |

## 9. 月度操作 Playbook（典型周期）

```bash
# 【仅首次部署】铺底：全员进 Pro
bash cost-opt/seed_baseline.sh

# 【月初~月底前，按上游排期，每次拿到加组清单就跑】
bash cost-opt/append_upgrades.sh today_plan.csv
#   → 检查 summary.json；若 failed>0，按第 6 节生成 retry.csv 重跑

# 【月底（清理日）】清空高级组，全员回落 Pro
bash cost-opt/clear_high_tiers.sh
#   → 核对 __after.csv：高级三组成员数应为 0，Pro 不变
```

校验某次结果（示例）：
```bash
AFTER=$(ls -t cost-opt/snapshots/clear_high_tiers_*__after.csv | head -1)
for g in aws-global-kiro-proplus aws-global-kiro-promax aws-global-kiro-power; do
  echo "$g: $(awk -F, -v G="$g" '$3==G{c++} END{print c+0}' "$AFTER")"
done   # 期望全部为 0
```

## 10. 测试

- **Mock 端到端**（无需云端，桩 + fixture，含失败注入；输出隔离到 `tests/.work`，不污染真实产物）：
  ```bash
  bash cost-opt/tests/test_e2e.sh    # 当前 28/28 通过
  ```
- **Example 端到端**（真实 IDC，`aco-test-` 隔离前缀）：
  ```bash
  python3 cost-opt/tests/example_setup.py  # 预置 200 用户 + 4 组 + 计划/配置
  bash    cost-opt/tests/run_example.sh    # 归零 → 铺底200 → 升级110 → 清理
  bash    cost-opt/tests/verify_example.sh # 快照校验
  ```
  结果见 `cost-opt/TEST_REPORT.md`。

## 11. 注意事项

- 目录名用 `cost-opt`（**不要** `auto-` 前缀；曾观察到 IDE/外部工具把 `auto-*` 目录当自动生成缓存清理）。
- `scim-config.json` 含访问令牌，务必在 `.gitignore` 中，切勿提交。
- 本工具**不创建/删除/改属性**用户，只增删组成员关系；保底组只增不清。
- 全量快照导出会遍历 IDC 全部用户（并发 8、重试 5），用户量大时单次流程耗时以分钟计属正常。

## 12. 纯 CLI 操作（不依赖本目录脚本）

这三个脚本的本质，就是循环调用下面几条 `scim_cli.py` 命令。如果你想手工执行、或自己写循环，用这一节即可。

> 直接用 CLI 不会自动产出 journal、重试、全量快照、幂等跳过——这些得自己补。脚本把这些都包好了，能用脚本还是建议用脚本。

### 12.1 两条通用准备命令

**查 groupId**（`--by-id` 要用）：
```bash
python3 scim_cli.py group list
# 每行输出：  <组名> [id: <groupId>]
```

**导出当前全量成员快照**（也是脚本里的 before/after 快照）：
```bash
python3 scim_cli.py group export -o snapshot.csv -w 8 -r 5
# CSV 三列：userName,userId,group（一个成员关系一行；不属任何组则 group 为空）
```

### 12.2 真正改成员的两条命令

| 动作 | 命令 |
|------|------|
| 加组 | `python3 scim_cli.py group add-member --by-id <groupId> <userId>` |
| 移除 | `python3 scim_cli.py group remove-member --by-id <groupId> <userId>` |

不加 `--by-id` 时，两个位置参数按**名字**解释（组 displayName + userName），CLI 会先做名字查找：
```bash
python3 scim_cli.py group add-member aws-global-kiro-pro alice@example.com
```
批量操作建议用 `--by-id`（省掉每次名字查找，和脚本一致）。

### 12.3 按流程组合

三个流程怎么把上面的命令串起来，见第 4 节每个流程下的「纯 CLI 的核心命令」(前后各 export 一次)。保底组(Pro)任何时候都**不**清空，全员月底回落到只剩 Pro 就是靠「只清高级组」。
