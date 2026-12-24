#!/usr/bin/env bash
# Verify the repository and GitHub state that can be checked mechanically
# before a ShowMesh pull request is called ready to merge. This does not run
# tests or perform a review; those results are reported separately in the PR.
set -euo pipefail

fail() {
  echo "pr-ready-check: $*" >&2
  exit 1
}

command -v git >/dev/null 2>&1 || fail "git is not installed"
command -v gh >/dev/null 2>&1 || fail "gh is not installed"
command -v jq >/dev/null 2>&1 || fail "jq is not installed"

root="$(git rev-parse --show-toplevel 2>/dev/null)" || fail "not inside a Git repository"
cd "$root"

branch="$(git branch --show-current)"
[ -n "$branch" ] || fail "HEAD is detached"
[ "$branch" != "main" ] || fail "refusing to check main; use a task branch"

dirty="$(git status --porcelain --untracked-files=normal)"
[ -z "$dirty" ] || fail "working tree is not clean"

upstream="$(git rev-parse --abbrev-ref '@{upstream}' 2>/dev/null)" || \
  fail "branch has no upstream; push it before checking PR readiness"
head_oid="$(git rev-parse HEAD)"
expected_head="${SHOWMESH_PR_READY_EXPECTED_HEAD:-}"
if [ -n "$expected_head" ] && [ "$head_oid" != "$expected_head" ]; then
  fail "local HEAD $head_oid changed from the gated commit $expected_head"
fi
upstream_oid="$(git rev-parse '@{upstream}')"
[ "$head_oid" = "$upstream_oid" ] || \
  fail "local HEAD does not match $upstream; push the final commit first"

pr_json="$(gh pr view --json number,url,state,headRefOid,isDraft,mergeStateStatus,statusCheckRollup)" || \
  fail "could not read a pull request for branch $branch"

pr_number="$(jq -r '.number' <<<"$pr_json")"
pr_url="$(jq -r '.url' <<<"$pr_json")"
pr_state="$(jq -r '.state' <<<"$pr_json")"
pr_head="$(jq -r '.headRefOid' <<<"$pr_json")"
is_draft="$(jq -r '.isDraft' <<<"$pr_json")"
merge_state="$(jq -r '.mergeStateStatus' <<<"$pr_json")"

[ "$pr_state" = "OPEN" ] || \
  fail "no open pull request found for branch $branch (PR #$pr_number is $pr_state)"
[ "$pr_head" = "$head_oid" ] || \
  fail "PR #$pr_number head $pr_head does not match local HEAD $head_oid"
[ "$is_draft" = "false" ] || fail "PR #$pr_number is still a draft"
[ "$merge_state" != "UNKNOWN" ] || \
  fail "PR #$pr_number merge state is UNKNOWN: GitHub is still computing it; run the command again"
[ "$merge_state" = "CLEAN" ] || \
  fail "PR #$pr_number merge state is $merge_state, not CLEAN"

check_count="$(jq '.statusCheckRollup | length' <<<"$pr_json")"
[ "$check_count" -gt 0 ] || fail "PR #$pr_number has no reported GitHub checks"

bad_checks="$(jq -r '
  [.statusCheckRollup[]
   | {name: (.name // .context // "unnamed check"), result: (.conclusion // .state // "PENDING")}
   # gh reports an unfinished check run with an empty conclusion, not null.
   | if .result == "" then .result = "PENDING" else . end
   | select(.result != "SUCCESS")
   | "\(.name)=\(.result)"]
  | join(", ")
' <<<"$pr_json")"
[ -z "$bad_checks" ] || fail "PR #$pr_number has checks that have not passed: $bad_checks"

# The rollup lists only what has been reported, so the full set of jobs comes
# from the CI run for this commit. A job added to ci.yml needs no change here.
runs_json="$(gh api "repos/{owner}/{repo}/actions/workflows/ci.yml/runs?head_sha=$head_oid&event=pull_request&per_page=100")" || \
  fail "could not read the CI runs for commit $head_oid"
run_json="$(jq -c '.workflow_runs | max_by(.run_number) // empty' <<<"$runs_json")"
[ -n "$run_json" ] || fail "PR #$pr_number has no CI run for commit $head_oid yet"

run_id="$(jq -r '.id' <<<"$run_json")"
run_result="$(jq -r 'if .status == "completed" then .conclusion else .status end' <<<"$run_json")"
[ "$run_result" = "success" ] || \
  fail "PR #$pr_number CI run $run_id is $run_result, not success"

jobs_json="$(gh api "repos/{owner}/{repo}/actions/runs/$run_id/jobs?per_page=100")" || \
  fail "could not read the jobs of CI run $run_id"
job_total="$(jq '.total_count' <<<"$jobs_json")"
job_listed="$(jq '.jobs | length' <<<"$jobs_json")"
[ "$job_listed" -gt 0 ] && [ "$job_listed" -eq "$job_total" ] || \
  fail "CI run $run_id lists $job_listed of $job_total jobs; cannot confirm the full set"

missing="$(jq -r --argjson pr "$pr_json" '
  ([.jobs[].name] - [$pr.statusCheckRollup[].name]) | join(", ")
' <<<"$jobs_json")"
[ -z "$missing" ] || fail "PR #$pr_number has not reported these CI jobs: $missing"

echo "pr-ready-check: PASS"
echo "pull-request: #$pr_number $pr_url"
echo "commit: $head_oid"
echo "github-checks: $check_count passed"
echo "merge-state: $merge_state"
