# Code Planning · 实现要点

## 1. CLI 增强：`scim_cli.py`

只动两条命令的参数与处理函数，**向后兼容**。

```python
# add-member：新增 --by-id；group/user 位置参数语义在 --by-id 下变为 groupId/userId
p = group_sub.add_parser('add-member', help='添加成员')
p.add_argument('group')   # 默认: 组 displayName；--by-id 时: groupId
p.add_argument('user')    # 默认: userName；--by-id 时: userId
p.add_argument('--by-id', action='store_true',
               help='将 group/user 解释为 groupId/userId，跳过名字查找')
p.set_defaults(func=cmd_group_add_member)

# remove-member 同上
```

处理函数：
```python
def cmd_group_add_member(args):
    client = get_client()
    try:
        if args.by_id:
            group_id, user_id = args.group, args.user
        else:
            group = client.find_group_by_name(args.group) or _err("组不存在")
            user  = client.find_user_by_username(args.user) or _err("用户不存在")
            group_id, user_id = group.id, user.id
        client.add_group_members(group_id, [user_id])
        print(f"✓ 添加 {args.user} 到 {args.group}")
        return 0
    except (SCIMClientError, ValueError) as e:
        print(f"✗ {e}", file=sys.stderr)
        return 1
    finally:
        client.close()
```
失败信息走 **stderr**（脚本能抓），并仍保留 `[<status>] <detail> (request: <id>)` 格式。

## 2. `cost-opt/tiers.json`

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

## 3. `lib_journal.sh`（共享 bash 库）

提供以下函数（脚本 `source` 它）：

- `aco_init <flow>`：设环境变量 `FLOW`、`TS`、`JOURNAL`、`SUMMARY`、`SNAPSHOT_BEFORE`、`SNAPSHOT_AFTER`，建好目录。
- `aco_export <output_csv>`：调 `python scim_cli.py group export -o <output_csv>`；失败重试。
- `aco_resolve_group_id <displayName>`：用 `python scim_cli.py group list` 输出 awk 提取 groupId，结果缓存到 bash 关联数组。
- `aco_journal <op> <groupName> <groupId> <userId> <userName> <level> <status> <attempts> <httpStatus> <reqId> <error>`：用 `jq -n -c` 写一行 JSONL。
- `aco_run_atomic <op> <groupName> <groupId> <userId> <userName> <level> -- <cmd...>`：执行命令，失败按 `RETRY=2` 指数退避重试；从 stderr 抠出 `[\d+]` HTTP 状态码与 `request: ...` 写入日志；产出一条 success/failed 记录。
- `aco_skip <op> <groupName> <groupId> <userId> <userName> <level> <reason>`：写一条 skipped。
- `aco_summary`：扫 `$JOURNAL` 用 jq 统计 success/skipped/failed 写入 `$SUMMARY`。
- `aco_finalize`：调 `aco_export "$SNAPSHOT_AFTER"`，强制；写 summary；按 fail 数返回退出码（≥1 失败则脚本非零退出，但日志/快照仍保证产出）。

## 4. `seed_baseline.sh`（操作 1：铺底）

```
aco_init seed_baseline
aco_export "$SNAPSHOT_BEFORE"           # 留底 + 用于幂等判断
BASELINE=$(jq -r .baseline_group tiers.json)
GID=$(aco_resolve_group_id "$BASELINE")
# 从 export csv 提全部 userId（去重）
awk -F, 'NR>1 && $2!="" {print $2"|"$1}' "$SNAPSHOT_BEFORE" | sort -u > /tmp/...
# 从 export csv 抽出每个 userId 当前所属组集合
# 对每个 userId:
#   if BASELINE in 当前组 → aco_skip already_member
#   else  aco_run_atomic add "$BASELINE" "$GID" "$UID" "$UNAME" baseline -- \
#              python scim_cli.py group add-member --by-id "$GID" "$UID"
aco_finalize
```

## 5. `append_upgrades.sh <plan.csv>`（操作 2：每日加组）

```
aco_init append_upgrades
aco_export "$SNAPSHOT_BEFORE"
# 解析 tiers.json 缓存 level→group 名；预先 resolve 三个高级组的 groupId
# 逐行读 plan.csv (userId,level):
#   - level 不在 tiers 里 → failed (reason=unknown_level)
#   - 已在目标组(查 SNAPSHOT_BEFORE) → skipped
#   - 否则 aco_run_atomic add ... -- python scim_cli.py group add-member --by-id ...
aco_finalize
```

输入 `plan.csv` 表头：`userId,level`（必须）；其它列忽略。空行/`#` 注释跳过。

## 6. `clear_high_tiers.sh`（操作 3：清空高级组）

```
aco_init clear_high_tiers
aco_export "$SNAPSHOT_BEFORE"           # 当场取成员 + 留底
# 对 tiers.json 每个高级组：
#   resolve groupId
#   从 SNAPSHOT_BEFORE 过滤出该组所有 userId
#   逐个 aco_run_atomic remove ... -- python scim_cli.py group remove-member --by-id ...
aco_finalize
```

## 7. 输出目录与文件命名

```
cost-opt/
├── tiers.json
├── lib_journal.sh
├── seed_baseline.sh
├── append_upgrades.sh
├── clear_high_tiers.sh
├── README.md
├── journals/<flow>_<UTC ISO>.jsonl
├── journals/<flow>_<UTC ISO>.summary.json
└── snapshots/<flow>_<UTC ISO>__before.csv
    snapshots/<flow>_<UTC ISO>__after.csv
```

时间戳格式 `YYYYMMDDTHHMMSSZ`（UTC），便于排序。

## 8. JSONL 记录字段（与 requirements.md §10 一致）

```json
{"ts":"2026-06-22T03:14:15Z","flow":"append_upgrades","op":"add",
 "group":"aws-global-kiro-power","groupId":"...","userId":"...","userName":"...",
 "level":"power","status":"success","attempts":1,
 "httpStatus":204,"exceptionRequestId":null,"error":null}
```

`status` ∈ `success | skipped | failed`。  
`failed` 行 `httpStatus`/`exceptionRequestId`/`error` 必含；其它行可为 null。

## 9. 退出码

- 0：所有原子操作 success 或 skipped。
- 1：至少一个 failed（即便如此，journal + snapshot_after 仍照常产出）。
- 2：先决条件失败（如 scim-config.json 缺失、tiers.json 无效、依赖 jq/awk 不可用）。

## 10. 依赖

- `python3` + 现有 `scim_cli.py`
- `jq`（写 JSONL）
- `awk` / `sed` / `grep`（macOS、Linux 默认有）
- 可选 `shellcheck`（开发时检查）
