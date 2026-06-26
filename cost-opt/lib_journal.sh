#!/usr/bin/env bash
# lib_journal.sh —— 方案A 共享库
#
# 由 seed_baseline.sh / append_upgrades.sh / clear_high_tiers.sh 通过 `source` 引入。
# 职责：初始化运行环境、调 export 取全量快照、解析组名→groupId、
#       为每个原子操作记录一行 JSONL、失败按指数退避重试、收尾产出 after 快照 + 汇总。
#
# 不变量：
#   - 每个原子操作必有 1 条 JSONL 记录
#   - 流程结束必出 snapshots/<flow>_<ts>__after.csv

set -uo pipefail

# ============ 全局配置 ============
ACO_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ACO_PROJECT_ROOT="$(cd "$ACO_LIB_DIR/.." && pwd)"
ACO_PYTHON="${ACO_PYTHON:-python3}"
ACO_CLI="${ACO_CLI:-$ACO_PROJECT_ROOT/scim_cli.py}"
ACO_RETRIES="${ACO_RETRIES:-2}"          # 失败重试次数（不含首次执行）
ACO_TIERS_JSON="${ACO_TIERS_JSON:-$ACO_LIB_DIR/tiers.json}"

# ============ 工具函数 ============
aco_log() { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*" >&2; }
aco_die() { aco_log "ERROR: $*"; exit 2; }
aco_iso_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

aco_check_deps() {
    command -v jq    >/dev/null 2>&1 || aco_die "依赖缺失: jq"
    command -v awk   >/dev/null 2>&1 || aco_die "依赖缺失: awk"
    command -v "$ACO_PYTHON" >/dev/null 2>&1 || aco_die "依赖缺失: $ACO_PYTHON"
    [[ -f "$ACO_CLI" ]] || aco_die "找不到 CLI: $ACO_CLI"
    [[ -f "$ACO_PROJECT_ROOT/scim-config.json" ]] \
        || aco_die "找不到 scim-config.json（应在 $ACO_PROJECT_ROOT/）"
    [[ -f "$ACO_TIERS_JSON" ]] || aco_die "找不到 tiers.json: $ACO_TIERS_JSON"
}

# ============ 初始化 ============
# 用法: aco_init <flow>
aco_init() {
    local flow="${1:-}"
    [[ -n "$flow" ]] || aco_die "aco_init: 缺少 flow 名"
    aco_check_deps

    ACO_FLOW="$flow"
    ACO_TS="$(date -u +%Y%m%dT%H%M%SZ)"
    ACO_EXPORT_FAILED=0
    ACO_TOTAL=0      # 预期操作总数（脚本用 aco_set_total 设置，用于进度 i/N）
    ACO_DONE=0       # 已处理操作数

    local base="${ACO_OUT_DIR:-$ACO_LIB_DIR}"
    local jdir="$base/journals"
    local sdir="$base/snapshots"
    mkdir -p "$jdir" "$sdir"

    ACO_JOURNAL="$jdir/${flow}_${ACO_TS}.jsonl"
    ACO_SUMMARY="$jdir/${flow}_${ACO_TS}.summary.json"
    ACO_SNAPSHOT_BEFORE="$sdir/${flow}_${ACO_TS}__before.csv"
    ACO_SNAPSHOT_AFTER="$sdir/${flow}_${ACO_TS}__after.csv"

    : > "$ACO_JOURNAL"   # 提前创建空 journal，确保即使一行都没执行也有该文件
    aco_log "flow=$ACO_FLOW ts=$ACO_TS"
    aco_log "journal=$ACO_JOURNAL"
}

# 设置预期操作总数（用于进度显示 i/N）
aco_set_total() { ACO_TOTAL="${1:-0}"; }

# ============ 全量快照（封装 group export，已内置 429/5xx 退避） ============
aco_export() {
    local out="$1"
    aco_log "导出全量快照 → $out"
    if ! "$ACO_PYTHON" "$ACO_CLI" group export -o "$out" -w 8 -r 5; then
        # group export 在个别用户反查重试用尽后仍失败 → 不可恢复错误。
        # 仍保留已写出的（部分）快照作为审计留底，但置位 ACO_EXPORT_FAILED 让流程非零退出。
        ACO_EXPORT_FAILED=1
        aco_log "ERROR: group export 存在重试后仍失败的用户反查：${out}（详见上方 ✗ 列表）"
        return 1
    fi
    if [[ ! -s "$out" ]]; then
        ACO_EXPORT_FAILED=1
        aco_log "ERROR: 导出文件为空：$out"
        return 1
    fi
    # scim_cli 的 csv.writer 产出 CRLF；统一去掉 \r，避免下游 awk 把 \r 黏进字段
    tr -d '\r' < "$out" > "$out.lf" && mv "$out.lf" "$out"
    return 0
}

# 前置快照若导出失败：不在不完整/脏快照上执行任何变更，立即非零退出（仍写 summary 留底）。
aco_require_clean_before() {
    [[ "${ACO_EXPORT_FAILED:-0}" -eq 0 ]] && return 0
    aco_log "FATAL: 前置全量快照导出存在未恢复失败 → 终止流程，不在不完整数据上执行变更"
    jq -nc \
        --arg flow "$ACO_FLOW" --arg ts "$ACO_TS" \
        --arg journal "$ACO_JOURNAL" --arg snapshot "$ACO_SNAPSHOT_BEFORE" \
        '{flow:$flow, ts:$ts, journal:$journal, snapshot:$snapshot,
          total:0, success:0, skipped:0, failed:0, fatal:"export_before_failed"}' \
        > "$ACO_SUMMARY" 2>/dev/null || true
    echo "FATAL: 前置快照导出失败，流程终止（退出码 1）。" >&2
    exit 1
}

# ============ groupId 解析（文件缓存，兼容 bash 3.2） ============
aco_resolve_group_id() {
    local name="$1"
    if [[ -z "${ACO_GROUP_LIST_CACHE:-}" || ! -f "${ACO_GROUP_LIST_CACHE:-/nonexistent}" ]]; then
        ACO_GROUP_LIST_CACHE="$(mktemp /tmp/aco_glist.XXXXXX)"
        "$ACO_PYTHON" "$ACO_CLI" group list 2>/dev/null > "$ACO_GROUP_LIST_CACHE" \
            || { rm -f "$ACO_GROUP_LIST_CACHE"; unset ACO_GROUP_LIST_CACHE; return 1; }
    fi
    local gid
    gid="$(awk -v n=" $name [" '
        index($0, n) > 0 { sub(/^.*\[id: /, ""); sub(/\].*$/, ""); print; exit }
    ' "$ACO_GROUP_LIST_CACHE")"
    [[ -n "$gid" ]] || return 1
    echo "$gid"
}

# ============ 写一行 JSONL ============
# 用法: aco_journal <op> <group> <groupId> <userId> <userName> <level> <status> <attempts> <httpStatus> <reqId> <error>
aco_journal() {
    local op="$1" gname="$2" gid="$3" uid="$4" uname="$5" level="$6"
    local status="$7" attempts="$8" http="$9" req="${10}" err="${11}"

    local attempts_j http_j
    [[ -n "$attempts" ]] && attempts_j="$attempts" || attempts_j="null"
    [[ -n "$http"     ]] && http_j="$http"         || http_j="null"

    jq -nc \
        --arg ts "$(aco_iso_now)" --arg flow "${ACO_FLOW:-unknown}" --arg op "$op" \
        --arg group "$gname" --arg groupId "$gid" --arg userId "$uid" \
        --arg userName "$uname" --arg level "$level" --arg status "$status" \
        --argjson attempts "$attempts_j" --argjson httpStatus "$http_j" \
        --arg exceptionRequestId "$req" --arg error "$err" \
        '{ts:$ts, flow:$flow, op:$op, group:$group, groupId:$groupId,
          userId:$userId, userName:$userName, level:$level, status:$status,
          attempts:$attempts, httpStatus:$httpStatus,
          exceptionRequestId: (if $exceptionRequestId=="" then null else $exceptionRequestId end),
          error: (if $error=="" then null else $error end)}' \
        >> "$ACO_JOURNAL"

    # —— 逐条进度（stderr），让长循环可观测 ——
    ACO_DONE=$(( ${ACO_DONE:-0} + 1 ))
    local sym
    case "$status" in
        success) sym="OK  " ;;
        skipped) sym="SKIP" ;;
        failed)  sym="FAIL" ;;
        *)       sym="??  " ;;
    esac
    local who="$uname"
    [[ -z "$who" || "$who" == "<unknown>" ]] && who="$uid"
    local pos
    if [[ "${ACO_TOTAL:-0}" -gt 0 ]]; then pos="${ACO_DONE}/${ACO_TOTAL}"; else pos="${ACO_DONE}"; fi
    echo "  [${pos}] ${sym} ${op} ${who} -> ${gname:-?}" >&2
}

# ============ 幂等跳过 ============
aco_skip() {
    local op="$1" gname="$2" gid="$3" uid="$4" uname="$5" level="$6"
    local reason="${7:-already_in_target_state}"
    aco_journal "$op" "$gname" "$gid" "$uid" "$uname" "$level" "skipped" 0 "" "" "$reason"
}

# ============ 执行单原子操作（自动重试 + 写日志） ============
# 用法: aco_run_atomic <op> <group> <groupId> <userId> <userName> <level> <cmd> [args...]
aco_run_atomic() {
    local op="$1" gname="$2" gid="$3" uid="$4" uname="$5" level="$6"
    shift 6

    local attempt=0
    local max=$((ACO_RETRIES + 1))
    local err_file http_status req_id err_msg sleep_s
    err_file="$(mktemp /tmp/aco_err.XXXXXX)"

    while (( attempt < max )); do
        attempt=$((attempt + 1))
        : > "$err_file"
        if "$@" >/dev/null 2>"$err_file"; then
            rm -f "$err_file"
            aco_journal "$op" "$gname" "$gid" "$uid" "$uname" "$level" "success" "$attempt" 204 "" ""
            return 0
        fi
        if (( attempt < max )); then
            sleep_s=$(awk "BEGIN{srand(); printf \"%.2f\", 0.5*(2^($attempt-1)) + (rand()*0.3)}")
            sleep "$sleep_s"
        fi
    done

    err_msg="$(tr -d '\n' < "$err_file")"
    rm -f "$err_file"

    http_status="$(echo "$err_msg" | grep -oE '\[[0-9]+\]' | head -1 | tr -d '[]')"
    req_id="$(echo "$err_msg" | grep -oE 'request: [^)]+' | head -1 | sed 's/request: //')"
    err_msg="$(echo "$err_msg" | sed 's/^.*✗ //')"

    aco_journal "$op" "$gname" "$gid" "$uid" "$uname" "$level" "failed" "$attempt" "$http_status" "$req_id" "$err_msg"
    return 1
}

# ============ 汇总 ============
aco_summary() {
    local total succ skip fail
    total="$(wc -l < "$ACO_JOURNAL" 2>/dev/null | tr -d ' ' || echo 0)"
    succ="$(grep -c '"status":"success"' "$ACO_JOURNAL" 2>/dev/null || echo 0)"
    skip="$(grep -c '"status":"skipped"' "$ACO_JOURNAL" 2>/dev/null || echo 0)"
    fail="$(grep -c '"status":"failed"'  "$ACO_JOURNAL" 2>/dev/null || echo 0)"
    [[ "$total" =~ ^[0-9]+$ ]] || total=0
    [[ "$succ"  =~ ^[0-9]+$ ]] || succ=0
    [[ "$skip"  =~ ^[0-9]+$ ]] || skip=0
    [[ "$fail"  =~ ^[0-9]+$ ]] || fail=0

    jq -nc \
        --arg flow "$ACO_FLOW" --arg ts "$ACO_TS" \
        --arg journal "$ACO_JOURNAL" --arg snapshot "$ACO_SNAPSHOT_AFTER" \
        --argjson total "$total" --argjson success "$succ" \
        --argjson skipped "$skip" --argjson failed "$fail" \
        '{flow:$flow, ts:$ts, journal:$journal, snapshot:$snapshot,
          total:$total, success:$success, skipped:$skipped, failed:$failed}' \
        > "$ACO_SUMMARY"

    echo
    echo "===== ${ACO_FLOW} 完成 ====="
    echo "成功 $succ / 跳过 $skip / 失败 $fail （共 $total 条）"
    echo "journal:  $ACO_JOURNAL"
    echo "summary:  $ACO_SUMMARY"
    echo "snapshot: $ACO_SNAPSHOT_AFTER"
    [[ "$fail" -eq 0 ]]
}

# ============ 收尾（必出 after 快照 + 汇总；任何未恢复失败 → 非零退出） ============
aco_finalize() {
    aco_export "$ACO_SNAPSHOT_AFTER" || true   # 失败已置 ACO_EXPORT_FAILED；仍要继续出 summary
    aco_summary || true                        # summary 必出（即便有失败）

    local fail
    fail="$(grep -c '"status":"failed"' "$ACO_JOURNAL" 2>/dev/null || echo 0)"
    [[ "$fail" =~ ^[0-9]+$ ]] || fail=0

    if [[ "${ACO_EXPORT_FAILED:-0}" -ne 0 || "$fail" -gt 0 ]]; then
        aco_log "FAILED: 存在重试后仍失败的原子操作($fail) 或 导出错误(export_failed=${ACO_EXPORT_FAILED:-0}) → 退出码 1"
        return 1
    fi
    aco_log "OK: 全部 success/skipped 且导出无错误 → 退出码 0"
    return 0
}

aco_cleanup() {
    [[ -n "${ACO_GROUP_LIST_CACHE:-}" && -f "$ACO_GROUP_LIST_CACHE" ]] && rm -f "$ACO_GROUP_LIST_CACHE"
    unset ACO_GROUP_LIST_CACHE
}
