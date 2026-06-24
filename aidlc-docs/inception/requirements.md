# Requirements · 方案A IDC 订阅变更执行脚本

> 版本 v0.1（草案，待 requirements-questions.md 作答后定稿）
> 范围：方案A 中“修改 IDC 组配置”的执行环节。决策/用量/账单/报告均不在本范围。

## 1. 背景与目标

方案A（每日增量升级 + 月底统一复位）需要对 AWS Identity Center 的订阅组成员做三类变更。
本项目在既有 `scim_cli.py` 之上，提供 3 个可审计、可重试、留快照的 shell 编排脚本，
让“改 IDC 组成员”这一步骤稳定、可追溯、出错可恢复。

## 2. 既有系统上下文（逆向工程结论）

- `aws_idc_scim/client.py`：SCIM 客户端。`add_group_members(group_id, [user_id])` /
  `remove_group_members(...)` 底层按 **ID** 操作，每 100 个一批 PATCH；当前**无重试、无持久化日志**。
- `scim_cli.py` 提供原子命令（本项目复用）：
  - `group add-member <组名> <userName>`：加单个成员（内部按名字查 id）
  - `group remove-member <组名> <userName>`：移除单个成员
  - `group export -o <file> [-w N] [-r N]`：导出全部用户及所属组（CSV: `userName,userId,group`），**自带 429/5xx 退避重试**
  - `group list`：列出组（`displayName + id`）
- 已有 `clear_group_members.py`：用空成员 full-sync 清空某组（逐用户判断、较慢，本项目用快照优化替代）。

## 3. 操作模型（不对称：整月只加，月底一次清）

### 操作 1 · 首次铺底（一次性）
- 取出 IDC **全部用户** → 全部加入 **保底组（Pro）**。
- 无需任何输入清单。已在 Pro 的跳过（幂等）。

### 操作 2 · 每日加组（贯穿整月，唯一吃清单）
- 输入：客户“加组清单” `userId, level`（level ∈ 高级档）。
- 将每个用户加入 level 对应的高级组（Pro+/ProMax/Power）。永远只加，无删除。
- 已在目标组的跳过（幂等）。

### 操作 3 · 月底清理高级组（一次性）
- 将 Pro+/ProMax/Power **三个高级组整组成员清空**；保底组 Pro 不动 → 所有人回落到只剩 Pro。
- 无需任何输入清单；成员从快照取出后逐条移除。

## 4. 实现方式（方案 A：纯 shell 编排）

三个脚本结构同构：
```
1. group export                      # 取当前状态（用于 userId→userName 映射、判幂等、确定成员）
2. 逐条调用现有 CLI 原子命令          # add-member / remove-member，每条命令可见
   - 成功 → 记 success
   - 失败 → 退避重试 ≥1 次；仍失败 → 记 failed（含 exceptionRequestId 等错误详情）
   - 已满足目标状态 → 记 skipped
3. group export                      # 收尾：强制产出全量快照（必出）
```

## 5. 输入契约

- **加组清单（仅操作 2 需要，客户提供）**：CSV，至少含
  - `userId`（必填，执行主键）
  - `level`（必填，目标级别）
- 铺底、清理：**无需任何清单**，数据由系统从 IDC / 快照自取。
- `userName` 不由客户提供；日志中由系统从快照按 `userId` 回填，查不到记 `<unknown>`，不影响执行。

## 6. 配置 `tiers.json`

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
- `baseline_group`：保底组，永不清空。
- `tiers`：高级组。加组时 level→组名；月底清理即清空这些组。
- 阈值/组名变更只改此文件。

## 7. 硬性不变量（MUST）

- **不变量 1 · 原子操作日志必须存在**：每个“用户↔组”原子变更都有一条 JSONL 记录；
  批量提交也展开成 per-user 行（成功批每人记 success，失败批每人记 failed）。
  逐行追加写并立即 flush；进程中途崩溃，已执行操作的日志不丢。
  失败行必含 `httpStatus` / `exceptionRequestId` / `error` / `attempts`。
- **不变量 2 · export snapshot 必须存在**：每个流程结束**必出**一份全量快照（命令内置收尾步骤）；
  即使本次有失败操作也照常产出；带时间戳归档不覆盖历史；未成功产出快照则流程以非零退出码标记。

## 8. 重试与幂等

- 失败至少重试 1 次（默认 2 次，指数退避 + 抖动，复用 `group export` 的退避策略）。
- 幂等：加组时已在组 / 清理时不在组 → 记 `skipped`，不报错。

## 9. 产物目录约定

```
tiers.json                              # 配置
<scripts>/                              # 3 个 shell 脚本（命名待定）
journals/<flow>_<时间戳>.jsonl          # 原子操作日志（必存在）
journals/<flow>_<时间戳>.summary.json   # 成功/跳过/失败 汇总
snapshots/<flow>_<时间戳>.csv           # 全量快照（收尾必出）
```

## 10. 日志记录字段（每条原子操作）

```json
{"ts":"ISO8601","flow":"append","op":"add","group":"aws-global-kiro-power",
 "userId":"...","userName":"...","level":"power","status":"success|skipped|failed",
 "attempts":1,"httpStatus":204,"exceptionRequestId":null,"error":null}
```

## 11. 范围之外（Out of Scope）

- CUR 用量计算、升级阈值决策、账单解析、月度成本报告。
- 24h 传播间隔的时间判断（由排期/上游保证）。
- 任何对 IDC 用户本身的创建/删除/改属性（本项目只动组成员关系）。

## 12. 验收标准（草案）

- 三个脚本均能：逐条调用现有 CLI、对失败重试 ≥1 次、为每个原子操作落一条日志、收尾产出全量快照。
- 加组/清理满足幂等（重复执行不产生重复或错误变更）。
- 任一流程异常中断后，可凭 journal 识别已完成/失败项并安全重跑。


---

## 13. 已锁定决策（v0.2 · 来自 requirements-questions.md）

| 决策点 | 选择 |
|--------|------|
| 编排实现 | **纯 bash**（用 awk/jq 解析 CSV、写 JSONL、控制重试；每个写操作仍 `python scim_cli.py group add-member` 一条条调） |
| CLI 增强 | 给 `group add-member` / `group remove-member` 增加 **`--by-id`** 选项（接 userId/groupId 直传，跳过名字查找）|
| level 形式 | 符号名（`proplus` / `promax` / `power`），经 `tiers.json` 翻译 |
| 清理高级组的成员来源 | **当场取**：流程开头跑一次 `group export`，过滤出三个高级组的成员；该 export 同时作为"清理前快照"留底 |
| 重试 | 默认 2 次（指数退避 + 抖动） |
| 目录结构 | 新建 **`cost-opt/`** 子目录统一存放（脚本 + tiers.json + journals/ + snapshots/） |

## 14. 交付物清单（基于上面的决策）

1. CLI 小增强：`scim_cli.py` 给 `add-member` / `remove-member` 增加 `--by-id` 开关。
2. 新目录 `cost-opt/`：
   - `tiers.json` — 保底组与高级组映射
   - `seed_baseline.sh` — 操作 1：铺底（取全部用户 → 全加 Pro）
   - `append_upgrades.sh <plan.csv>` — 操作 2：照清单加组
   - `clear_high_tiers.sh` — 操作 3：清空三个高级组
   - `lib_journal.sh` — 共享 bash 库：jq 写 JSONL、重试、汇总
3. 运行期产物（运行时自动产生）：
   - `cost-opt/journals/<flow>_<ts>.jsonl` + `.summary.json`
   - `cost-opt/snapshots/<flow>_<ts>.csv`
