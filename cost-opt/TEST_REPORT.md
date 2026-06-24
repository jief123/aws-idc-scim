# 方案A · IDC 订阅变更执行器 —— 端到端测试报告

- **测试日期**：2026-06-24（UTC）
- **被测对象**：`cost-opt/` 三个编排脚本（`seed_baseline.sh` / `append_upgrades.sh` / `clear_high_tiers.sh`）+ 共享库 `lib_journal.sh`，底层调用既有 `scim_cli.py`（含 `--by-id`）
- **测试环境**：**真实 AWS Identity Center（IDC）SCIM 端点**，使用 `aco-test-` 隔离前缀，不触碰任何生产用户/组
- **结论**：✅ **全部通过**。归零 → 铺底200 → 升级110 → 清理 四步全部成功（本轮 0 失败），关键不变量与新的"失败即非零退出"语义均验证通过。

---

## 1. 测试范围

模拟方案A 月度周期中**改 IDC 组成员**的完整链路，并验证：每个原子操作都有 JSONL 日志、每个流程结束出全量快照、失败能被记录并重试、**任何重试用尽仍失败的情况都会让程序非零退出**。

## 2. 测试装置（fixtures）

由 `cost-opt/tests/example_setup.py` 预置，全部 `aco-test-` 前缀，可重复运行（已存在则复用）：

| 资源 | 数量 / 取值 |
|------|------|
| 测试用户 | 200（`aco-test-0001@example.com` … `aco-test-0200@example.com`） |
| 保底组 | `aco-test-pro` |
| 高级组 | `aco-test-proplus` / `aco-test-promax` / `aco-test-power` |
| 升级名单 | 从 200 人随机抽 110（seed=42），随机分配三档 |

计划/配置文件（`cost-opt/tests/example/`）：`baseline_plan.csv`(200) · `upgrade_plan.csv`(110) · `chosen_110.txt` · `user_ids.txt` · `example_tiers.json` · `example_tiers_baseline.json` · `example_tiers_reset.json`。

> IDC 当时共 734 个用户，其中 200 个为本次测试用户；每次全量快照导出均覆盖全部 734 用户。

## 3. 执行步骤与结果

编排脚本：`cost-opt/tests/run_example.sh`。STEP 1~3 各产出 `journals/<flow>_<ts>.jsonl` + `.summary.json` 以及 `snapshots/<flow>_<ts>__before.csv` / `__after.csv`。STEP 0 归零输出丢到临时 `.reset/`（用完即删，不计入正式产物）。

| 步骤 | flow / 时间戳(UTC) | total | success | skipped | failed | 退出码 |
|------|------|------:|------:|------:|------:|:--:|
| STEP0 归零 | clear（reset 配置，清空 4 组）| 310 | 310 | 0 | 0 | 0 |
| STEP1 铺底 | `append_upgrades_20260624T015202Z` | 200 | **200** | 0 | 0 | 0 |
| STEP2 升级 | `append_upgrades_20260624T015845Z` | 110 | **110** | 0 | 0 | 0 |
| STEP3 清理 | `clear_high_tiers_20260624T020324Z` | 110 | **110** | 0 | 0 | 0 |

### 3.1 各阶段组成员数（来自 after 快照校验）

| 组 | STEP1 后 | STEP2 后 | STEP3 后 |
|------|------:|------:|------:|
| `aco-test-pro`（保底） | **200** | 200 | **200** |
| `aco-test-proplus` | 0 | 35 | 0 |
| `aco-test-promax` | 0 | 32 | 0 |
| `aco-test-power` | 0 | 43 | 0 |
| 高级三组合计 | 0 | **110** | **0** |

- STEP1 后保底组恰好 **200**（归零后全新加入，本轮 0 失败）。
- STEP2 后高级三组合计 = 35+32+43 = **110**，与升级名单完全一致；保底组不受影响。
- STEP3 后高级三组全部归 **0**；升级过的 110 人清理后**无一**残留在任何高级组（交叉校验 = 0）；保底组保持 **200**。

## 4. 不变量与失败语义验证

| 项 | 验证情况 |
|------|------|
| ① 每个原子操作都有 1 条 journal 记录 | ✅ STEP1~3 共 420 条（200+110+110），逐条可查 |
| ② 每个流程结束必出 after 全量快照 | ✅ 三个 `__after.csv` 均生成 |
| ③ 失败必记录错误信息 + 至少重试 1 次 | ✅ 本轮 0 失败；失败路径由 mock Test 4 与既往真实网络超时（已修为简洁错误行）覆盖 |
| ④ 保底组只增不清空 | ✅ pro 全程 200→200→200 |
| ⑤ 清理只清高级组、整组清空 | ✅ 三高级组归 0，pro 不动 |
| ⑥ **任何重试用尽仍失败 → 非零退出** | ✅ 见下 |

### 失败即非零退出（本次新增语义）

按用户要求，所有"重试用尽仍无法成功"的错误都会让程序非零退出（方案 B：跑完整批、记录全部失败、收尾仍出快照，但只要有未恢复失败即退出码 1）：

- **原子操作失败** → 该条记 `failed`，整批跑完后退出码 1。
- **全量导出 export 个别用户反查失败** → 视为失败：前置导出失败立即硬退出（退出码 1、不在脏快照上动手、summary 标 `fatal:export_before_failed`、不产 after 快照）；收尾导出失败也置退出码 1。
- **clear 时高级组无法解析 groupId** → 记一条 `failed`（`group_not_found_or_resolve_failed`），不再静默漏清。
- **网络/TLS/超时异常** → 在 CLI 层兜底成简洁 `✗ <类型>: <消息>`，不再把整段 traceback 灌进 journal。

这些路径由 mock 端到端测试覆盖。

## 5. Mock 端到端测试

`cost-opt/tests/test_e2e.sh`（`fake_cli.py` 桩 + fixture，含失败注入；输出隔离到 `tests/.work`）：**28/28 通过**。覆盖三流程的 success/skipped/failed（含 unknown_level、429 注入、字段完整性），以及 **Test 4：前置 export 失败 → 硬退出**（验证不在脏快照上操作、summary 标 fatal、无 after 快照）。

## 6. 子代理审查整改（本轮一并修复）

独立代码审查发现并已修复：
- **C1** 导出"任一用户反查失败即整体失败"→ 不再 `aco_die` 混淆成 exit 2，改为明确的失败语义（前置硬退出 / 收尾置 1）。
- **M2** 连接级错误吐 4KB traceback → CLI 兜底成简洁错误行。
- **M4** clear 组解析失败静默漏清 → 改记 `failed`。
- **根因修复** mock 测试曾误删真实 journals/snapshots：新增 `ACO_OUT_DIR` 输出隔离，mock 只写 `tests/.work`。
- **遗留** M3（`awk -F,` 不识别 CSV 引号）：当前 userName=email 不触发，列为已知限制。

## 7. 产物清单

```
cost-opt/
├── journals/   append_upgrades_20260624T015202Z.{jsonl,summary.json}   # STEP1 铺底
│               append_upgrades_20260624T015845Z.{jsonl,summary.json}   # STEP2 升级
│               clear_high_tiers_20260624T020324Z.{jsonl,summary.json}  # STEP3 清理
├── snapshots/  对应 3 组 __before.csv / __after.csv 全量快照
└── tests/
    ├── example_setup.py    # 预置 200 用户 + 4 组 + 计划/配置
    ├── run_example.sh      # 归零 → 铺底 → 升级 → 清理
    ├── verify_example.sh   # 三阶段快照校验
    ├── test_e2e.sh         # mock 端到端（28/28，输出隔离到 .work）
    └── example/            # 计划/配置文件 + run.log 过程日志
```

## 8. 测试结论

✅ **方案A 执行器在真实 IDC 环境下功能正确、行为符合设计**。归零/铺底/升级/清理四流程闭环可用；本轮 0 失败、四步退出码均 0；失败记录、重试、失败即非零退出、全量快照、保底组保护等关键约束全部验证通过。
