#!/usr/bin/env bash
# verify_example.sh —— 用 after 快照校验全量示例测试的三阶段结果
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

EX="cost-opt/tests/example"
BASE_AFTER=$(ls -t cost-opt/snapshots/append_upgrades_*__after.csv | sed -n '2p')   # STEP1 铺底 after（较旧的那个 append after）
UP_AFTER=$(ls -t cost-opt/snapshots/append_upgrades_*__after.csv | sed -n '1p')     # STEP2 升级 after（最新 append after）
CLR_AFTER=$(ls -t cost-opt/snapshots/clear_high_tiers_*__after.csv | head -1)

echo "STEP1 after = $(basename "$BASE_AFTER")"
echo "STEP2 after = $(basename "$UP_AFTER")"
echo "STEP3 after = $(basename "$CLR_AFTER")"
echo

count_group() { awk -F, -v G="$2" 'NR>1 && $3==G {c++} END{print c+0}' "$1"; }

echo "=========== STEP1 铺底后 ==========="
echo "  aco-test-pro 成员: $(count_group "$BASE_AFTER" aco-test-pro)  (期望 200，若 <200 见 journal failed)"
echo
echo "=========== STEP2 升级后 ==========="
for g in aco-test-pro aco-test-proplus aco-test-promax aco-test-power; do
  echo "  $g: $(count_group "$UP_AFTER" "$g")"
done
echo "  (高级三组合计应=110)"
echo
echo "=========== STEP3 清理后 ==========="
for g in aco-test-pro aco-test-proplus aco-test-promax aco-test-power; do
  echo "  $g: $(count_group "$CLR_AFTER" "$g")"
done
echo "  (高级三组应=0; pro 保持不变)"
echo
awk -F, 'NR>1{print $1}' "$EX/upgrade_plan.csv" | sort -u > /tmp/up110.txt
awk -F, '(NR>1)&&($3=="aco-test-proplus"||$3=="aco-test-promax"||$3=="aco-test-power"){print $2}' "$CLR_AFTER" | sort -u > /tmp/high_after.txt
echo "  升级的110人中清理后仍在高级组: $(comm -12 /tmp/up110.txt /tmp/high_after.txt | wc -l | tr -d ' ')  (期望 0)"
rm -f /tmp/up110.txt /tmp/high_after.txt
