# Requirements 澄清问题

请在每题 `[Answer]:` 后填写选项字母（如不满足，选最后的 Other 并补充说明）。答完告诉我“done”。

## Question 1
方案A 选了“纯 shell 编排”，但纯 bash 解析 CSV / 映射 userId→userName / 写 JSONL 日志比较别扭。
“编排胶水”用哪种实现？（无论哪种，每个原子写操作仍是一条可见的 `scim_cli.py` 调用）

A) 纯 bash（用 awk/jq 解析 CSV 和写日志）
B) Python 编排脚本：用 Python 读清单/快照、写 JSONL、控制重试，但每个加/删操作仍 `subprocess` 调 `python scim_cli.py group add-member ...`（每条命令可见、可审计）
C) Other（在下方 [Answer]: 后描述）

[Answer]: A

## Question 2
客户给的是 `userId`，而现有 `group add-member` 收的是 `userName`（内部再查 id）。怎么处理？

A) 给 CLI 的 `add-member`/`remove-member` 增加 `--by-id` 选项，脚本直接传 userId（更快，省去 userId→userName 映射和一次内部查询；属对 CLI 的小增强）
B) 不改 CLI：脚本先从 export 快照把 userId→userName 映射出来，再按 userName 调用（CLI 零改动，但每条命令多一次内部查询、稍慢）
C) Other（在下方 [Answer]: 后描述）

[Answer]: 你说的A，IDC支持吗？？？

## Question 3
加组清单里的 `level` 用什么形式？

A) 符号名（`proplus` / `promax` / `power`），由 `tiers.json` 翻译成实际 IDC 组名
B) 直接写 IDC 组名（如 `aws-global-kiro-power`），省去 tiers.json 的级别映射
C) Other（在下方 [Answer]: 后描述）

[Answer]: A

## Question 4
月底“清理高级组”时，要清空的成员名单从哪里取？

A) 清理前先现做一次 `group export`，用这份最新快照确定成员（更准，推荐）
B) 复用最近一次已有的快照（更快，但可能不是最新）
C) Other（在下方 [Answer]: 后描述）

[Answer]: 为什么需要高级组的成员名单，我只是要把整个组清空，从哪里来，从系统里来啊。

## Question 5
失败重试的默认次数（满足“至少重试 1 次”）？

A) 2 次（指数退避 + 抖动）
B) 3 次
C) 1 次
D) Other（在下方 [Answer]: 后描述）

[Answer]: A

## Question 6
脚本、配置、日志、快照放在哪个目录结构下？

A) 新建 `plan_a/` 子目录统一存放（脚本 + tiers.json + journals/ + snapshots/）
B) 脚本放仓库根目录，与现有脚本平级；日志/快照各自建顶层目录
C) Other（在下方 [Answer]: 后描述）

[Answer]: 放在一个单独的目录，叫自动成本优化（英文）



---

# 澄清追问（基于你对 Q2/Q4 的反问）

## Question 2-Clarify · CLI 增加 `--by-id` 选项
说明：IDC 底层 SCIM API 就是按 userId 操作的（不存在"不支持"问题）。现有 CLI 的 `add-member <组名> <userName>`
只是 CLI 层为方便人手操作做了名字→ID 的查找。本项目是程序驱动、客户给的就是 userId，让 CLI 直接吃 ID 更顺。

请确认：

A) 同意给 CLI 加 `--by-id` 选项（接收 userId，跳过名字查找；脚本调用形如
   `python scim_cli.py group add-member --by-id <groupId> <userId>`）
B) 不改 CLI，脚本仍用 userName 调用（每条命令多一次内部查询、稍慢）
C) Other（在下方 [Answer]: 后描述）

[Answer]: A

## Question 4-Clarify · "整组清空" 的成员从哪取
说明：受 AWS IDC SCIM 限制——不支持 replace；GET /Groups 不返回成员；remove 必须指定移除哪个成员。
因此"清空高级组"实操上需要：先取出当前组成员 → 逐个 remove。"从系统取成员"这一步绕不开，
区别只在用哪个手段取。本系统**不需要你给清单**，自动从 IDC 取。

请选择取成员的手段（语义上都是"从 IDC 取当前真实成员"）：

A) 流程一开始跑一次 `group export`，拿到全部用户的组归属，过滤出三个高级组的成员；同时这份 export 就作为
   "清理前快照"留底（推荐：一次性、有快照、复用已有命令的并发与重试）
B) 用 `list_group_members(<高级组id>)` 对每个高级组单独反查成员（语义更直接，但要单独再加一次 export 作为
   清理前快照）
C) 开发时先实测 `PATCH op=remove, path=members`（无 filter）能否一次清空整个组；若 IDC 支持就用这种方式
   （仍需先获取一次成员名单用于写 per-user 日志，但 SCIM 调用更少）
D) Other（在下方 [Answer]: 后描述）

[Answer]: A（用户答"当场取"；A/B 均为实时取，A 一次性高效且同时产出清理前快照，故采用 A） · 目录名（英文）
你写"自动成本优化（英文）"。请确认采用以下英文目录名之一：

D) Other（在下方 [Answer]: 后描述）

[Answer]: A（用户授权"自己选"，采用最清晰的 `cost-opt/`）
