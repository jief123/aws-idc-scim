#!/usr/bin/env bash
# append_upgrades.sh —— 方案A · 操作 2：每日加组（追加高级订阅组）
# 输入 plan.csv 必含 userId 和 level 两列（其它列忽略）。
# level 必须是 tiers.json 中 tiers 下的 key。整月只 add 不删；已在目标组记 skipped。
#
# 用法: bash append_upgrades.sh <plan.csv>

set -uo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_journal.sh"

plan_csv="${1:-}"
[[ -n "$plan_csv" ]] || aco_die "用法: bash append_upgrades.sh <plan.csv>"
[[ -f "$plan_csv" ]] || aco_die "找不到 plan 文件: $plan_csv"

aco_init append_upgrades
trap aco_cleanup EXIT
aco_log "plan=$plan_csv"

aco_export "$ACO_SNAPSHOT_BEFORE" || true
aco_require_clean_before

# 预生成映射文件（兼容 bash 3.2 无关联数组）
membership_file="$(mktemp /tmp/aco_membership.XXXXXX)"
uname_file="$(mktemp /tmp/aco_uname.XXXXXX)"
awk -F, -v MEM="$membership_file" -v UNF="$uname_file" '
    NR>1 && $2!="" {
        if (!(($2) in seen)) { seen[$2]=1; uname[$2]=$1 }
        if ($3 != "") print $2 "|" $3 > MEM
    }
    END { for (u in seen) print u "\t" uname[u] > UNF }
' "$ACO_SNAPSHOT_BEFORE"

# 预解析 tiers.json: level → (groupName, groupId)
tier_map_file="$(mktemp /tmp/aco_tier_map.XXXXXX)"
while IFS=$'\t' read -r lvl gname; do
    if gid=$(aco_resolve_group_id "$gname"); then
        printf "%s\t%s\t%s\n" "$lvl" "$gname" "$gid" >> "$tier_map_file"
        aco_log "tier $lvl → $gname [$gid]"
    else
        aco_log "WARN: tier '$lvl' 对应组 '$gname' 在 IDC 中找不到"
    fi
done < <(jq -r '.tiers | to_entries[] | "\(.key)\t\(.value)"' "$ACO_TIERS_JSON")

# 标准化 plan.csv（按表头位置取 userId/level）
plan_norm="$(mktemp /tmp/aco_plan_norm.XXXXXX)"
awk -F, '
    { sub(/\r$/, "") }
    NR==1 {
        for (i=1; i<=NF; i++) { h=$i; gsub(/^[ \t"]+|[ \t"]+$/, "", h);
            if (h=="userId") iu=i; if (h=="level") il=i }
        if (!iu || !il) { print "ERROR: plan.csv 需要 userId 和 level 列" > "/dev/stderr"; exit 2 }
        next
    }
    /^[ \t]*$/ { next }
    /^#/      { next }
    $iu!="" && $il!="" { print $iu "\t" $il }
' "$plan_csv" > "$plan_norm" || aco_die "plan.csv 解析失败（表头需要 userId 与 level）"

plan_total=$(wc -l < "$plan_norm" | tr -d ' ')
aco_log "plan 条目数=$plan_total"
aco_set_total "$plan_total"

while IFS=$'\t' read -r user_id level; do
    tier_row=$(awk -F'\t' -v L="$level" '$1==L {print; exit}' "$tier_map_file")
    if [[ -z "$tier_row" ]]; then
        aco_journal add "" "" "$user_id" "" "$level" "failed" 0 "" "" "unknown_level_or_group_missing"
        continue
    fi
    g_name=$(printf '%s' "$tier_row" | cut -f2)
    g_id=$(  printf '%s' "$tier_row" | cut -f3)

    u_name=$(awk -F'\t' -v U="$user_id" '$1==U {print $2; exit}' "$uname_file")
    [[ -z "$u_name" ]] && u_name="<unknown>"

    if grep -Fxq "$user_id|$g_name" "$membership_file"; then
        aco_skip add "$g_name" "$g_id" "$user_id" "$u_name" "$level" already_member
    else
        aco_run_atomic add "$g_name" "$g_id" "$user_id" "$u_name" "$level" \
            "$ACO_PYTHON" "$ACO_CLI" group add-member --by-id "$g_id" "$user_id" || true
    fi
done < "$plan_norm"

rm -f "$plan_norm" "$tier_map_file" "$membership_file" "$uname_file"
aco_finalize
exit $?
