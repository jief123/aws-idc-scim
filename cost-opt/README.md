# cost-opt · 方案A IDC 订阅变更执行器

把"方案A 平台侧自动优化"中**改 IDC 组成员**这一段落地的工具集。三个脚本调用既有 `scim_cli.py` 原子命令完成铺底 / 每日加组 / 月底清空高级组，每个原子操作都有 JSONL 日志，失败自动重试，流程结束必出全量快照。

> 决策、用量、账单、报告**不在本工具范围**——本工具只接受"该加哪些组"的清单（铺底/清理则无需清单），其它由上游系统/排期负责。
>
> 注：目录名用 `cost-opt`（不要用 `auto-` 前缀，IDE/外部工具会把 `auto-*` 目录当自动生成缓存清理掉）。

## 1. 依赖

- `python3` + 项目根 `scim_cli.py`（已含 `--by-id` 选项）
- `scim-config.json`（项目根，含 `scim_endpoint` + `scim_token`）
- `jq`、`awk`（macOS 没 jq 用 `brew install jq`）
- bash 3.2+

## 2. 配置 `tiers.json`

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

- `baseline_group`：保底组（Pro），**永不清空**。
- `tiers`：高级档组；`level` 符号名经此映射成 IDC 组名。

## 3. 三个流程

### 流程 0 · 首次铺底（一次性）
```bash
bash cost-opt/seed_baseline.sh
```
取出 IDC 全部用户，全部加入 `baseline_group`。无需清单。已在 Pro 的自动 `skipped`。

### 流程 1 · 每日加组（Day 1 ~ Month end −2）
```bash
bash cost-opt/append_upgrades.sh <plan.csv>
```
`<plan.csv>` 必含 `userId` 和 `level` 两列：
```csv
userId,level
904418a0-c031-7000-c5b2-abc,power
512c77b1-2a82-4081-12f7-def,promax
```
`level` 必须是 `tiers.json` 的 key。永远只 add。已在目标组的自动 `skipped`（幂等）。

### 流程 2 · 月底清空高级组（Month end −1）
```bash
bash cost-opt/clear_high_tiers.sh
```
把 `tiers.json` 的 `.tiers` 下所有高级组整组成员清空。保底组不动 → 所有人回落到只剩 Pro。无需清单。

## 4. 产物

```
cost-opt/
├── journals/<flow>_<UTC时间戳>.jsonl          # 原子操作日志
├── journals/<flow>_<UTC时间戳>.summary.json   # 汇总
├── snapshots/<flow>_<UTC时间戳>__before.csv   # 操作前快照
└── snapshots/<flow>_<UTC时间戳>__after.csv    # 操作后快照（必出）
```

### journal 字段
```json
{"ts":"2026-06-22T03:14:15Z","flow":"append_upgrades","op":"add",
 "group":"aws-global-kiro-power","groupId":"a1b2-...","userId":"904418a0-...",
 "userName":"alice@example.com","level":"power","status":"success",
 "attempts":1,"httpStatus":204,"exceptionRequestId":null,"error":null}
```
`status` ∈ `success`/`skipped`/`failed`；`failed` 行一定带 `httpStatus`、`exceptionRequestId`、`error`、`attempts`。

### 失败重试
```bash
jq -c 'select(.status=="failed")' journals/append_upgrades_<ts>.jsonl
jq -r 'select(.status=="failed") | [.userId,.level] | @csv' \
    journals/append_upgrades_<ts>.jsonl > retry.csv
# 在 retry.csv 头部加 "userId,level"，然后 bash append_upgrades.sh retry.csv
```

## 5. 关键约定

- **执行主键 = userId + groupId**：客户给 userId，CLI 用 `--by-id` 直传。
- **不变量 1**：每个用户↔组原子变更都有一条 journal 记录。
- **不变量 2**：每个流程结束必出 `__after.csv` 快照，即便中途有失败也照常产出。
- **重试**：默认 2 次（指数退避 + 抖动），`ACO_RETRIES` 可覆盖。
- **退出码**：`0` 全成功且导出无错误；`1` 任何重试用尽仍失败（原子操作 failed / export 个别用户反查失败 / 组无法解析）；`2` 先决条件失败。前置导出失败会立即硬退出（退出码 1）且不产 after 快照（详见 USAGE.md 第 7 节）。

## 6. 环境变量

| 变量 | 默认 | 说明 |
|------|------|------|
| `ACO_PYTHON` | `python3` | Python 解释器 |
| `ACO_CLI` | `<repo>/scim_cli.py` | scim_cli.py 路径 |
| `ACO_RETRIES` | `2` | 失败重试次数（不含首次） |
| `ACO_TIERS_JSON` | `<这里>/tiers.json` | tiers 配置路径 |

## 7. 测试

```bash
bash cost-opt/tests/test_e2e.sh
```
用 `fake_cli.py` 桩 + fixture 端到端验证三流程（含失败注入）。当前 28/28 通过。

## 8. 不在本工具范围

- 用量计算、升级阈值决策、账单对账、月度成本报告
- 24h 传播间隔的时间判断（由排期/上游保证）
- 对 IDC 用户的创建/删除/属性变更（本工具只动组成员关系）
