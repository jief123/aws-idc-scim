# cost-opt — Kiro Subscription Cost-Tier Optimizer

A small toolkit that executes the **IAM Identity Center (IDC) group-membership changes** behind
Kiro's "Plan A" subscription cost optimization. It sits on top of the existing `scim_cli.py` and
turns three operations — *seed baseline*, *daily upgrades*, *month-end reset* — into auditable,
retryable, idempotent flows.

> Scope: this tool only changes **group memberships** in IDC. It does **not** pull usage,
> decide thresholds, reconcile bills, or generate reports. Those belong to upstream systems.
> You give it "who should be in which group"; it makes that true, logs every step, and snapshots
> the full state before and after.

---

## 1. Why this exists (the optimization in one minute)

Kiro subscriptions are tiered. Each tier is an IDC group; a user's billed tier follows the
**highest** group they belong to under the same profile.

| Tier | Monthly | Included credits | Overage |
|------|---------|------------------|---------|
| Pro (baseline) | $20 | 1,000 | $0.04/cr |
| Pro+ | $40 | 2,000 | $0.04/cr |
| Pro Max | $100 | 5,000 | $0.04/cr |
| Power | $200 | 10,000 | $0.04/cr |

For any monthly usage there is a single cheapest tier (break-evens at **1,500 / 3,500 / 7,500**
credits). Upgrades take effect immediately and are **re-billed across the whole month**, so the
month-end cost is identical no matter which day you upgrade.

The strategy:

1. **Keep everyone on the baseline tier (Pro) permanently.**
2. **During the month, only ever *add* users to higher tiers** as their usage crosses a threshold.
   Never remove anything mid-month, so a user always holds at least one valid subscription (no gap).
3. **At month end, clear every higher-tier group**, leaving only the baseline. Downgrades take
   effect next month, so the current month is still billed (and credited) at the highest tier reached.

Net effect: "credits scale up with usage this month; everything resets to baseline next month",
with no line-of-business involvement. The reason for the daily (not once-a-month) upgrade model is
**credit availability / user experience**, not extra savings — the cost is the same either way.

---

## 2. The three operations → the three scripts

| # | Operation | When | Script | Effect |
|---|-----------|------|--------|--------|
| 0 | Seed baseline | First-time deploy (once) | `seed_baseline.sh` | Add **all** IDC users to the baseline group |
| 1 | Daily upgrades | Day 1 … (month end − 2) | `append_upgrades.sh <plan.csv>` | **Add** listed users to higher-tier groups (add-only) |
| 2 | Month-end reset | Month end − 1 | `clear_high_tiers.sh` | **Empty** every higher-tier group; baseline untouched |

The baseline group is **never cleared** — that is what guarantees everyone falls back to Pro
(and only Pro) at reset.

---

## 3. Prerequisites

| Dependency | Notes |
|------------|-------|
| `python3` | runs `scim_cli.py` |
| `scim_cli.py` | repo root; already has `group add-member/remove-member --by-id` |
| `scim-config.json` | repo root; holds `scim_endpoint` + `scim_token` (**secret — gitignored**) |
| `jq` | JSON processing |
| `awk` / `bash 3.2+` | bundled on macOS |

Quick check:

```bash
python3 scim_cli.py group list   # should list IDC groups
jq --version
```

---

## 4. Configuration — `tiers.json`

Maps tier keys to real IDC group names. **If a group name or tier changes, edit only this file.**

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

- `baseline_group` — the Pro tier; **never cleared**.
- `tiers` — higher-tier groups. The `level` column in a plan must be one of these keys
  (`proplus` / `promax` / `power`).

## 5. Input — the plan file (`plan.csv`)

Only the *daily upgrades* flow needs one. It must contain `userId` and `level` columns
(extra columns are ignored; column order is free):

```csv
userId,level
904418a0-c031-7000-c5b2-abcdef000001,power
512c77b1-2a82-4081-12f7-abcdef000002,promax
```

- `userId` — the IDC user id (the execution key; passed straight through with `--by-id`).
- `level` — must match a key under `tiers` in `tiers.json`; otherwise the row is recorded `failed`
  (`unknown_level_or_group_missing`).
- *Seed baseline* and *month-end reset* need **no** plan.

## 6. Running

### With the scripts (recommended)

```bash
# Operation 0 — first-time only: put everyone on the baseline tier
bash cost-opt/seed_baseline.sh

# Operation 1 — daily, whenever you get an upgrade list
bash cost-opt/append_upgrades.sh path/to/plan.csv

# Operation 2 — month end: clear all higher tiers, everyone falls back to Pro
bash cost-opt/clear_high_tiers.sh
```

Every flow prints **live per-operation progress** to stderr, e.g.:

```
  [37/215] OK   add alice@example.com -> aws-global-kiro-pro
  [38/215] SKIP add bob@example.com -> aws-global-kiro-pro
  [39/215] FAIL add carol@example.com -> aws-global-kiro-pro
```

Format: `[done/total] STATUS op user -> group`, where STATUS is `OK` / `SKIP` / `FAIL`.

### With raw CLI (no scripts)

The scripts just loop over a few `scim_cli.py` commands. Manually, the core commands are:

```bash
# Look up a group id (needed for --by-id)
python3 scim_cli.py group list

# Full membership snapshot (also the before/after audit artifact)
python3 scim_cli.py group export -o snapshot.csv -w 8 -r 5   # columns: userName,userId,group

# Add / remove a member (by name; CLI resolves the id)
python3 scim_cli.py group add-member    aws-global-kiro-power <userName>
python3 scim_cli.py group remove-member aws-global-kiro-power <userName>
# or by id (skips name lookup; better for batch)
python3 scim_cli.py group add-member --by-id <groupId> <userId>
```

**Always export before and after** each operation: the *before* export is both your input
(the user/member list) and a pre-change backup; the *after* export is for verification and audit.
The scripts do both exports automatically.

## 7. Outputs

Each run writes (under `cost-opt/`, where `<flow>` is the operation and `<ts>` a UTC timestamp):

```
journals/<flow>_<ts>.jsonl          # one JSON line per atomic operation
journals/<flow>_<ts>.summary.json   # totals: total / success / skipped / failed
snapshots/<flow>_<ts>__before.csv   # full snapshot before
snapshots/<flow>_<ts>__after.csv    # full snapshot after
```

A journal line:

```json
{"ts":"...","flow":"append_upgrades","op":"add","group":"aws-global-kiro-power",
 "groupId":"...","userId":"...","userName":"alice@example.com","level":"power",
 "status":"success","attempts":1,"httpStatus":204,"exceptionRequestId":null,"error":null}
```

Snapshot CSV columns: `userName,userId,group` (one row per membership; empty `group` = in no group).

## 8. Failure semantics & exit codes

**Core rule: any error that cannot be retried successfully causes a non-zero exit. The flow never
returns 0 while something is still broken.**

| Code | Meaning |
|------|---------|
| `0` | all success/skipped, and the full export had no per-user failures |
| `1` | at least one atomic op `failed` after retries, OR `group export` had unrecoverable per-user failures, OR a configured tier group could not be resolved |
| `2` | precondition failure (missing `jq` / config / `tiers.json`) — nothing was changed |

Behavior:

- **Batch, then fail**: a single failed op does not abort the batch; all rows are processed and
  logged, then the run exits `1` if anything failed. Re-run the failed subset (filter the journal
  for `"status":"failed"`, rebuild a small plan, run again).
- **Bad pre-snapshot = hard stop**: if the *before* export has unrecoverable failures, the flow
  stops immediately (exit `1`), writes a summary marked `"fatal":"export_before_failed"`, and does
  **not** touch any membership — it will not act on an incomplete snapshot.
- Each atomic op auto-retries with exponential backoff (`ACO_RETRIES`, default 2 retries).

## 9. Environment variables

| Var | Default | Purpose |
|-----|---------|---------|
| `ACO_PYTHON` | `python3` | Python interpreter |
| `ACO_CLI` | `<repo>/scim_cli.py` | CLI path |
| `ACO_RETRIES` | `2` | retries per op (excluding the first attempt) |
| `ACO_TIERS_JSON` | `cost-opt/tiers.json` | tiers config path |
| `ACO_OUT_DIR` | `cost-opt/` | output root for journals/snapshots (tests isolate to `tests/.work`) |

## 10. Monthly playbook

```bash
# [first deployment only] baseline everyone to Pro
bash cost-opt/seed_baseline.sh

# [Day 1 .. month end -2] each time upstream hands you an upgrade list
bash cost-opt/append_upgrades.sh today_plan.csv
#   check summary.json; if failed > 0, build a retry plan from the journal and re-run

# [month end -1] reset: clear all higher tiers, everyone back to Pro
bash cost-opt/clear_high_tiers.sh
#   verify __after.csv: higher-tier groups should be empty, baseline unchanged
```

Note the **"stop-adding" cutoff at month end − 2**: an add and the month-end clear must be at least
~24h apart so the change propagates from IDC to Kiro. Stopping adds two days before the reset keeps
that gap.

## 11. Safety notes

- This tool only **adds/removes group memberships**. It never creates/deletes/edits users, and the
  baseline group is add-only (never cleared).
- `scim-config.json` holds an access token — keep it gitignored, never commit it.
- Run artifacts (`journals/`, `snapshots/`) contain real user data and are gitignored.
- A full export walks every IDC user (concurrency 8, retries 5); for large tenants a single flow
  taking minutes is normal.

## 12. Testing

```bash
# mock end-to-end (no cloud; stub CLI + fixtures; isolated to tests/.work)
bash cost-opt/tests/test_e2e.sh

# real-IDC example (aco-test- isolation prefix): reset -> baseline 200 -> upgrade 110 -> clear
python3 cost-opt/tests/example_setup.py
bash    cost-opt/tests/run_example.sh
bash    cost-opt/tests/verify_example.sh
```

See `TEST_REPORT.md` for the latest results. Chinese docs: `README.md` (overview) and
`USAGE.md` (full manual).
