#!/usr/bin/env bash
# clear_high_tiers.sh —— 方案A · 操作 3：月底统一清空高级组
# 把 tiers.json 中 .tiers 下所有高级组整组成员清空。baseline 组不动 → 所有人回落到 Pro。
# 成员名单当场从 IDC 取（group export 一次拉全），该 export 同时作为清理前快照留底。
#
# 用法: bash clear_high_tiers.sh

set -uo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_journal.sh"

aco_init clear_high_tiers
trap aco_cleanup EXIT

aco_export "$ACO_SNAPSHOT_BEFORE" || true
aco_require_clean_before

high_tier_count=$(jq '.tiers | length' "$ACO_TIERS_JSON")
aco_log "高级组数量=$high_tier_count"

# 预统计待清理成员总数（用于进度 i/N）
clear_total=0
while IFS= read -r _g; do
    _c=$(awk -F, -v G="$_g" 'NR>1 && $3==G && $2!="" {n++} END{print n+0}' "$ACO_SNAPSHOT_BEFORE")
    clear_total=$(( clear_total + _c ))
done < <(jq -r '.tiers[]' "$ACO_TIERS_JSON")
aco_set_total "$clear_total"
aco_log "待清理成员总数=$clear_total"

while IFS=$'\t' read -r lvl gname; do
    aco_log "处理 tier=$lvl group=$gname"
    gid=$(aco_resolve_group_id "$gname") || gid=""
    if [[ -z "$gid" ]]; then
        aco_log "ERROR: 组 '$gname' 无法解析 groupId（不存在或 group list 异常）→ 记 failed，流程将非零退出"
        aco_journal remove "$gname" "" "" "" "$lvl" "failed" 0 "" "" "group_not_found_or_resolve_failed"
        continue
    fi

    member_file="$(mktemp /tmp/aco_members.XXXXXX)"
    awk -F, -v G="$gname" 'NR>1 && $3==G && $2!="" {print $2 "\t" $1}' \
        "$ACO_SNAPSHOT_BEFORE" > "$member_file"

    cnt=$(wc -l < "$member_file" | tr -d ' ')
    aco_log "  组 '$gname' 当前成员=$cnt"

    while IFS=$'\t' read -r user_id user_name; do
        [[ -z "$user_id" ]] && continue
        [[ -z "$user_name" ]] && user_name="<unknown>"
        aco_run_atomic remove "$gname" "$gid" "$user_id" "$user_name" "$lvl" \
            "$ACO_PYTHON" "$ACO_CLI" group remove-member --by-id "$gid" "$user_id" || true
    done < "$member_file"

    rm -f "$member_file"
done < <(jq -r '.tiers | to_entries[] | "\(.key)\t\(.value)"' "$ACO_TIERS_JSON")

aco_finalize
exit $?
