# AI-DLC Audit Trail

记录所有关键用户输入与阶段决策（含时间戳）。

## 2026-06-22

- **[Workspace Detection]** 检测到 Brownfield 项目（Python，既有 `aws_idc_scim` + `scim_cli.py`）。结论：在既有 CLI 之上新增脚本。
- **[Requirements · 对话纪要]** 经多轮澄清，用户确认以下需求要点：
  - 操作语义不对称：整月只“加组”；月底一次性“清空高级组”，所有人回落到保底 Pro。
  - “清空高级组” = 把 Pro+/ProMax/Power 三个组**整组成员清空**，不是逐用户删除；无需任何清单。
  - 首次铺底 = 取出 IDC 全部用户，全部加进 Pro 组；无需用户提供清单。
  - 客户只提供“加组清单”，内容为 `userId + 增补级别(level)`；不提供 email/userName/baseline 清单。
  - userName 仅用于日志可读性，由系统从 export 快照回填；查不到不影响执行。
  - 执行主键用 userId（API 底层即按 ID）。
  - 批量执行可接受；失败必须记录错误信息并至少重试 1 次。
  - 实现选 **方案 A**：纯 shell 壳，逐条调用现有 CLI（`group add-member`/`remove-member`/`export`），每条命令可见。
  - 两条硬性不变量：原子操作日志必须存在；export snapshot 必须存在。
- **[Requirements Questions]** 创建 `requirements-questions.md`，待用户作答剩余实现细节。

- **[Requirements · 澄清回执]** 用户回答澄清问题：Q2-Clarify=A（CLI 加 --by-id）；Q4-Clarify=当场取（采用 A：一次 export 兼当快照）；Q6-Clarify=用户授权自选，采用 `auto-cost-optimization/`。requirements.md 追加 v0.2 决策表与交付物清单。
- **[Workflow Planning]** 产出 `inception/plans/execution-plan.md`。决策：跳过 User Stories / Application Design / Units / Functional Design / NFR / Infrastructure Design（理由：项目为既有 CLI 之上的小工具集，业务逻辑已在需求中充分固化）。仅执行 Code Planning + Code Generation + Build and Test。等待用户审批。
- **[Workflow Planning · 批准]** 用户批准执行计划。
- **[Code Planning]** 产出 `construction/implementation-plan.md`，明确 5 个文件 + CLI `--by-id` 增强的接口和实现要点。
- **[Code Generation]** 完成：
  - `scim_cli.py` 给 `group add-member` / `remove-member` 加 `--by-id` 选项；失败信息引到 stderr。
  - 新建 `auto-cost-optimization/`：`tiers.json`、`lib_journal.sh`（13 个 aco_* 函数）、`seed_baseline.sh`、`append_upgrades.sh`、`clear_high_tiers.sh`、`README.md`，外加 `tests/`（fake_cli.py 桩 + 4 个 fixture + 测试驱动）。
- **[Build and Test]** 端到端 mock 测试 23/23 通过：
  - seed_baseline: 4 success / 2 skipped / 1 failed（注入），日志与快照齐
  - append_upgrades: 2 success / 2 skipped / 2 failed（含 unknown_level + 429 注入），failed 行字段完整（httpStatus / exceptionRequestId / error）
  - clear_high_tiers: 3 success / 1 failed，每个高级组按当前快照成员逐个 remove
- **[Test Fixes]** 修复两 bug：
  - `seed_baseline.sh`：bash 3.2 + set -u 下 `$total，` UTF-8 字节误并入变量名 → 改用 `${total}` 显式界定。
  - `test_e2e.sh`：`grep -c || echo 0` 在无匹配时输出 "0\n0" → 改用 awk 一次性出数。
- **[Incident & Recovery]** 期间观察到外部因素两次清理新建文件：
  1. `scim_cli.py` 被 git 显示 deleted（HEAD 还在）→ `git restore` + 重新打 `--by-id` 补丁。
  2. 紧接着 `auto-cost-optimization/` 整个目录消失（其中文件不在 git，无法 restore）→ 用 fs_write 重写 13 个文件（4 个核心脚本 + README + tiers.json + tests/ 下 6 个）。
  恢复后端到端测试再次 23/23 通过。原因未确认（aidlc-docs/ 未受影响，疑为 IDE/外部工具针对性清理）。建议用户在 IDE 侧检查相关配置；如再次发生，可考虑 `git add -N` 把目录至少索引化，便于 restore。
  3. 第三次：`rm -rf journals snapshots` 后整个 `auto-cost-optimization/` 又消失。定位根因：**`auto-` 前缀**疑似触发 IDE/外部工具对"自动生成缓存目录"的清理（新建 `cost-opt-probe/` 探针 20s 未被清，佐证）。**最终把代码目录改名为 `cost-opt/`**（无 auto- 前缀），重建全部文件后 23/23 通过且目录稳定。aidlc-docs 内引用同步改为 `cost-opt`（本条以上的历史叙述保留旧名以反映真实过程）。

## 2026-06-23（续）· LIVE 端到端测试（真实云端 IDC，aco-test- 隔离前缀）

- **[Live Test · 编排]** 新增 `cost-opt/tests/run_live.sh`（三步串行）与 `verify_live.sh`（快照校验），对真实 IDC 跑完整流程。测试资源全部用 `aco-test-` 前缀，200 用户 + 4 组（pro/proplus/promax/power），由 `live_setup.py` 预建。
- **[Live Test · 结果]** 三流程全部完成并经 after 快照校验：
  - STEP1 铺底（append + baseline tiers，200 人 → aco-test-pro）：success 195 / failed 5。5 条失败均为 **TLS handshake / ConnectTimeout 瞬时网络超时**（非逻辑错误），journal 完整记录 3 次 attempts + error，退出码 1（符合“至少一条 failed → exit 1”约定）。
  - STEP2 升级（append + high tiers，随机 110 人）：success 110 / failed 0。proplus 35 / promax 32 / power 43 = 110，pro 保持 195 不变。
  - STEP3 清理（clear_high_tiers，整组清空 3 个高级组）：success 110 / failed 0。三个高级组成员归 0，pro 保持 195 不变；升级的 110 人清理后**无一**残留在任何高级组。
- **[Live Test · 重试验证]** 用 journal 提取 5 条 failed userId 生成 `retry_baseline.csv`，经同一 `append_upgrades.sh` 重跑：success 5 / failed 0 → aco-test-pro 最终 **200/200**。验证了 README 第 4 节文档化的失败重试工作流端到端可用。
- **[结论]** 两条硬性不变量在真实环境得到验证：① 每个原子操作均有 journal 记录（含失败的 httpStatus/attempts/error）；② 每个流程结束均产出 after 全量快照。错误记录 + 自动重试 + 手动重试补偿链路全部跑通。

## 2026-06-24 · 失败语义强化（用户新需求）+ 子代理审查整改

- **[需求变更]** 用户确认：**任何重试用尽仍无法成功的错误，程序必须抛错（非零）退出**；采用**方案 B**（跑完整批、记录全部失败、收尾仍出快照，但只要有未恢复失败即退出码 1）；并明确"全量导出 export 个别用户反查失败也算失败"。
- **[子代理审查]** 启动 sub-agent 对 cost-opt 全量逻辑独立审查：业务语义正确，但发现 1 critical + 4 major（C1 导出"任一失败即整体失败"脆弱、M2 连接级错误吐 traceback、M3 awk 不识别 CSV 引号、M4 clear 组解析失败静默漏清）。已核对源码确认 C1/M2/M4 属实。
- **[整改]** 按新语义 + 审查结论修改：
  - `scim_cli.py`：`group add-member/remove-member` 增加 `except Exception` 兜底 → 网络/TLS 异常变简洁 `✗ 类型: 消息`，不再整段 traceback（修 M2）。
  - `lib_journal.sh`：`aco_export` 不再 `aco_die`，改为置位 `ACO_EXPORT_FAILED` 并返回 1；新增 `aco_require_clean_before`（前置导出失败→立即退出 1 + 写 `fatal:export_before_failed` summary，不在脏快照上操作）；`aco_finalize` 改为依据 (failed>0 || export_failed) 决定退出码（修 C1）。新增 `ACO_OUT_DIR` 输出目录覆盖。
  - `clear_high_tiers.sh`：组无法解析 groupId 时改为记一条 `failed`（`group_not_found_or_resolve_failed`）而非静默跳过（修 M4）。
  - 三脚本前置导出后统一调用 `aco_require_clean_before`。
  - 修复 bash 3.2 + set -u 下 `$out（` 多字节并入变量名的坑 → `${out}`。
- **[测试]** mock 端到端扩到 **28/28 通过**，新增 Test 4（前置 export 失败→硬退出、无原子操作、summary 标 fatal、无 after 快照）。
- **[事故与根因]** 本次运行 mock 测试时，`test_e2e.sh` 旧逻辑会 `rm` 真实 `cost-opt/journals|snapshots` 下对应 flow 前缀的文件 → **误删了上一轮 LIVE 测试的 journal/snapshot 证据**（cost-opt 未纳入 git，无法 restore）。根因：mock 测试与生产产物共用目录。**整改**：lib_journal 支持 `ACO_OUT_DIR`，`test_e2e.sh` 将输出隔离到 `tests/.work` 且只清理该沙箱，绝不再触碰真实产物。LIVE 报告数值仍准确（已记录），但原始证据文件已用修复加固后的代码**重新跑一遍 LIVE 测试**重建。
- **[遗留建议]** ① 强烈建议把 `cost-opt/` 纳入 git（至少代码与文档），journal/snapshot 可 .gitignore 但代码需可追溯。② M3（awk 不识别 CSV 引号）暂留为已知限制：当前 userName=email 不触发；若 userName 可能含逗号需改用 csv 感知解析。

## 2026-06-24（续）· 重命名 live→example + 全量重测

- **[用户要求]** ① 不再用 "live" 命名（太奇怪），统一改 "example"；② 重新做一遍全量测试。
- **[重命名]** `tests/live/`→`tests/example/`；`live_setup.py`→`example_setup.py`；`run_live.sh`→`run_example.sh`；`verify_live.sh`→`verify_example.sh`；`live_tiers*.json`→`example_tiers*.json`；`LIVE_TEST_REPORT.md`→`TEST_REPORT.md`。脚本内引用、USAGE/README 同步更新。
- **[新增 reset 步骤]** `run_example.sh` 加 STEP0 归零：用 `example_tiers_reset.json`（4 组全列入 .tiers）调 clear 一次清空 4 组，输出丢临时 `.reset/` 用完即删，使全量测试从干净状态开始（faithful 200 全新铺底）。
- **[全量重测结果]** 归零(清 200+35+32+43=310) → 铺底 200/200 → 升级 110/110 → 清理 110/110，**全程 0 失败、四步退出码均 0**；verify 校验：STEP1 pro=200；STEP2 高级三组 35/32/43=110；STEP3 高级三组归 0、pro 仍 200、110 人交叉校验残留=0。证据 journal/snapshot 已用修复加固后的代码重建。
- **[说明]** 上一轮被误删的旧 LIVE 证据不再恢复；本轮 example 测试即为权威结果，报告见 cost-opt/TEST_REPORT.md。
