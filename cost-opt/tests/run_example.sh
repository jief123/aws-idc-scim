#!/usr/bin/env bash
# run_example.sh —— 方案A 完整端到端示例测试编排（真实 IDC，aco-test- 隔离前缀）
#   STEP 0 归零:   清空 4 个 aco-test 组，让全量测试从干净状态开始（输出丢到 .reset，不计入正式产物）
#   STEP 1 铺底:   200 测试用户 → aco-test-pro
#   STEP 2 升级:   随机 110 人 → 高级三档(proplus/promax/power)
#   STEP 3 清理:   清空三个高级组（保底 pro 不动）
# 每步都走真实 CLI，产出 journal + before/after 快照。
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
EX="cost-opt/tests/example"

echo "########## STEP 0: RESET (清空 4 个 aco-test 组到空) ##########"
ACO_OUT_DIR="$EX/.reset" ACO_TIERS_JSON="$EX/example_tiers_reset.json" bash cost-opt/clear_high_tiers.sh
echo ">>> reset exit=$?"
rm -rf "$EX/.reset"
echo

echo "########## STEP 1: BASELINE (200 users -> aco-test-pro) ##########"
ACO_TIERS_JSON="$EX/example_tiers_baseline.json" bash cost-opt/append_upgrades.sh "$EX/baseline_plan.csv"
echo ">>> baseline exit=$?"
echo

echo "########## STEP 2: UPGRADE (110 users -> high tiers) ##########"
ACO_TIERS_JSON="$EX/example_tiers.json" bash cost-opt/append_upgrades.sh "$EX/upgrade_plan.csv"
echo ">>> upgrade exit=$?"
echo

echo "########## STEP 3: CLEAR HIGH TIERS ##########"
ACO_TIERS_JSON="$EX/example_tiers.json" bash cost-opt/clear_high_tiers.sh
echo ">>> clear exit=$?"
echo

echo "########## ALL DONE ##########"
