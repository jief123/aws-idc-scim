#!/usr/bin/env bash
# test_e2e.sh —— 三个流程的端到端 mock 测试（用 fake_cli.py 桩 + fixture）

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$(cd "$TESTS_DIR/.." && pwd)"   # cost-opt/ —— 三个被测脚本所在

export FAKE_EXPORT_FIXTURE="$TESTS_DIR/fixture_user_groups.csv"
export FAKE_GROUP_LIST_FIXTURE="$TESTS_DIR/fixture_group_list.txt"
export ACO_CLI="$TESTS_DIR/fake_cli.py"
export ACO_TIERS_JSON="$TESTS_DIR/tiers_test.json"
export ACO_RETRIES=1
# 关键：把 journal/snapshot 输出隔离到 tests/.work，绝不写进真实的 cost-opt/journals|snapshots
export ACO_OUT_DIR="$TESTS_DIR/.work"
ACO_DIR="$ACO_OUT_DIR"                        # 下面的 latest_* 助手都读这里
rm -rf "$ACO_OUT_DIR"
mkdir -p "$ACO_OUT_DIR/journals" "$ACO_OUT_DIR/snapshots"

FAILED=0
PASSED=0

assert_eq() {
    local label="$1" expect="$2" actual="$3"
    if [[ "$expect" == "$actual" ]]; then echo "  ✓ $label = $actual"; PASSED=$((PASSED+1))
    else echo "  ✗ $label: expected=$expect actual=$actual"; FAILED=$((FAILED+1)); fi
}

assert_file_exists() {
    local label="$1" path="$2"
    if [[ -s "$path" ]]; then echo "  ✓ $label exists"; PASSED=$((PASSED+1))
    else echo "  ✗ $label missing or empty: $path"; FAILED=$((FAILED+1)); fi
}

latest_journal() { ls -t "$ACO_DIR/journals/${1}_"*.jsonl 2>/dev/null | head -1; }
latest_summary() { ls -t "$ACO_DIR/journals/${1}_"*.summary.json 2>/dev/null | head -1; }
latest_snapshot_after() { ls -t "$ACO_DIR/snapshots/${1}_"*__after.csv 2>/dev/null | head -1; }
count_status() {
    local jf="$1" s="$2"
    if [[ -f "$jf" ]]; then awk -v s="\"status\":\"$s\"" 'index($0,s){n++} END{print n+0}' "$jf"; else echo 0; fi
}

echo "=== Test 1: seed_baseline.sh ==="
bash "$SCRIPTS_DIR/seed_baseline.sh"; RC=$?
echo "  exit code = $RC"
JF=$(latest_journal seed_baseline)
assert_file_exists "journal"        "$JF"
assert_file_exists "summary"        "$(latest_summary seed_baseline)"
assert_file_exists "snapshot_after" "$(latest_snapshot_after seed_baseline)"
assert_eq "seed success" 4 "$(count_status "$JF" success)"
assert_eq "seed skipped" 2 "$(count_status "$JF" skipped)"
assert_eq "seed failed"  1 "$(count_status "$JF" failed)"
assert_eq "seed exit"    1 "$RC"

echo
echo "=== Test 2: append_upgrades.sh ==="
bash "$SCRIPTS_DIR/append_upgrades.sh" "$TESTS_DIR/plan_test.csv"; RC=$?
echo "  exit code = $RC"
JF=$(latest_journal append_upgrades)
assert_file_exists "journal"        "$JF"
assert_file_exists "summary"        "$(latest_summary append_upgrades)"
assert_file_exists "snapshot_after" "$(latest_snapshot_after append_upgrades)"
assert_eq "append success" 2 "$(count_status "$JF" success)"
assert_eq "append skipped" 2 "$(count_status "$JF" skipped)"
assert_eq "append failed"  2 "$(count_status "$JF" failed)"
assert_eq "append exit"    1 "$RC"
HAS_FULL=$(jq -c 'select(.status=="failed" and .httpStatus==429 and (.exceptionRequestId|tostring|length>0))' "$JF" | wc -l | tr -d ' ')
assert_eq "append 429 failed 字段完整" 1 "$HAS_FULL"
HAS_UNK=$(jq -c 'select(.status=="failed" and .error=="unknown_level_or_group_missing")' "$JF" | wc -l | tr -d ' ')
assert_eq "append unknown_level" 1 "$HAS_UNK"

echo
echo "=== Test 3: clear_high_tiers.sh ==="
bash "$SCRIPTS_DIR/clear_high_tiers.sh"; RC=$?
echo "  exit code = $RC"
JF=$(latest_journal clear_high_tiers)
assert_file_exists "journal"        "$JF"
assert_file_exists "summary"        "$(latest_summary clear_high_tiers)"
assert_file_exists "snapshot_after" "$(latest_snapshot_after clear_high_tiers)"
assert_eq "clear success" 3 "$(count_status "$JF" success)"
assert_eq "clear skipped" 0 "$(count_status "$JF" skipped)"
assert_eq "clear failed"  1 "$(count_status "$JF" failed)"
assert_eq "clear exit"    1 "$RC"

echo
echo "=== Test 4: 前置 export 失败 → 硬退出（不在脏快照上动手）==="
rm -f "$ACO_DIR/journals/append_upgrades_"* "$ACO_DIR/snapshots/append_upgrades_"* 2>/dev/null || true
FAKE_EXPORT_FAIL=1 bash "$SCRIPTS_DIR/append_upgrades.sh" "$TESTS_DIR/plan_test.csv"; RC=$?
echo "  exit code = $RC"
assert_eq "export-fail 非零退出" 1 "$RC"
JF=$(latest_journal append_upgrades)
assert_eq "export-fail 未执行任何原子操作(success)" 0 "$(count_status "$JF" success)"
assert_eq "export-fail 未执行任何原子操作(failed)"  0 "$(count_status "$JF" failed)"
SUM=$(latest_summary append_upgrades)
assert_eq "export-fail summary 标记 fatal" "export_before_failed" "$(jq -r '.fatal // empty' "$SUM")"
AF=$(latest_snapshot_after append_upgrades)
if [[ -z "$AF" || ! -s "$AF" ]]; then echo "  ✓ export-fail 无 after 快照(预期,流程在前置即终止)"; PASSED=$((PASSED+1));
else echo "  ✗ export-fail 不应产出 after 快照: $AF"; FAILED=$((FAILED+1)); fi

echo
echo "=== Summary: $PASSED passed, $FAILED failed ==="
[[ $FAILED -eq 0 ]]
