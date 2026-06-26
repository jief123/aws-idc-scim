#!/usr/bin/env bash
# seed_baseline.sh —— 方案A · 操作 1：铺底
# 将 IDC 中所有用户加入保底组（tiers.json 的 baseline_group）。
# 已在保底组的用户记 skipped（幂等）。流程结束必出 after 快照。
#
# 用法: bash seed_baseline.sh
# 退出码: 0 全部 success/skipped；1 至少一条 failed；2 先决条件失败

set -uo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_journal.sh"

aco_init seed_baseline
trap aco_cleanup EXIT

baseline_name="$(jq -r .baseline_group "$ACO_TIERS_JSON")"
[[ -n "$baseline_name" && "$baseline_name" != "null" ]] || aco_die "tiers.json: baseline_group 缺失"
aco_log "baseline_group=$baseline_name"

aco_export "$ACO_SNAPSHOT_BEFORE" || true
aco_require_clean_before

baseline_gid="$(aco_resolve_group_id "$baseline_name")" \
    || aco_die "找不到 baseline 组在 IDC 中的 groupId: $baseline_name"
aco_log "baseline_gid=$baseline_gid"

# 从快照 CSV (userName,userId,group) 算出每个 userId 是否已在 baseline
plan_file="$(mktemp /tmp/aco_seed_plan.XXXXXX)"
awk -F, -v BASELINE="$baseline_name" '
    NR>1 && $2!="" {
        if (!(($2) in seen)) { seen[$2]=1; uname[$2]=$1 }
        if ($3 == BASELINE) inb[$2]=1
    }
    END { for (u in seen) print u "\t" uname[u] "\t" (inb[u] ? "IN" : "OUT") }
' "$ACO_SNAPSHOT_BEFORE" > "$plan_file"

total=$(wc -l < "$plan_file" | tr -d ' ')
need=$(awk -F'\t' '$3=="OUT"' "$plan_file" | wc -l | tr -d ' ')
aco_log "用户总数=${total}，需加 baseline=${need}"
aco_set_total "$total"

while IFS=$'\t' read -r user_id user_name state; do
    if [[ "$state" == "IN" ]]; then
        aco_skip add "$baseline_name" "$baseline_gid" "$user_id" "$user_name" "baseline" already_member
    else
        aco_run_atomic add "$baseline_name" "$baseline_gid" "$user_id" "$user_name" "baseline" \
            "$ACO_PYTHON" "$ACO_CLI" group add-member --by-id "$baseline_gid" "$user_id" || true
    fi
done < "$plan_file"

rm -f "$plan_file"
aco_finalize
exit $?
