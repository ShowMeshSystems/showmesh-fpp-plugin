#!/usr/bin/env bash
# Runs pr-ready-check.sh against fake git and gh commands. Needs jq; no network.
# Usage: bash scripts/test-pr-ready-check.sh
set -uo pipefail

script="$(cd "$(dirname "$0")" && pwd)/pr-ready-check.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

cat > "$tmp/bin/git" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  "rev-parse --show-toplevel") echo "$FAKE_ROOT" ;;
  "branch --show-current") echo "$FAKE_BRANCH" ;;
  # The bare form stands for a user with status.showUntrackedFiles=no.
  "status --porcelain") printf '%s' "$FAKE_DIRTY" ;;
  "status --porcelain --untracked-files=normal") printf '%s%s' "$FAKE_DIRTY" "$FAKE_UNTRACKED" ;;
  "rev-parse --abbrev-ref @{upstream}")
    [ -z "$FAKE_NO_UPSTREAM" ] || exit 128
    echo "origin/$FAKE_BRANCH" ;;
  "rev-parse HEAD") echo aaa111 ;;
  "rev-parse @{upstream}") echo "$FAKE_UPSTREAM" ;;
  *) echo "fake git: unexpected: $*" >&2; exit 2 ;;
esac
FAKE

cat > "$tmp/bin/gh" <<'FAKE'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view")
    [ "$FAKE_FAIL" != pr ] || { echo "HTTP 401: Bad credentials" >&2; exit 1; }
    cat "$FAKE_ROOT/pr.json" ;;
  "api "*/jobs\?*)
    [ "$FAKE_FAIL" != jobs ] || exit 1
    cat "$FAKE_ROOT/jobs.json" ;;
  "api "*/workflows/ci.yml/runs\?head_sha=aaa111\&event=pull_request\&*)
    [ "$FAKE_FAIL" != runs ] || exit 1
    cat "$FAKE_ROOT/runs.json" ;;
  *) echo "fake gh: unexpected: $*" >&2; exit 2 ;;
esac
FAKE
chmod +x "$tmp/bin/git" "$tmp/bin/gh"

reset() {
  export FAKE_ROOT="$tmp" FAKE_BRANCH=task FAKE_DIRTY="" FAKE_UPSTREAM=aaa111
  export FAKE_UNTRACKED="" FAKE_NO_UPSTREAM="" FAKE_FAIL=""
  unset SHOWMESH_PR_READY_EXPECTED_HEAD
  cat > "$tmp/pr.json" <<'JSON'
{"number":7,"url":"https://example.invalid/pull/7","state":"OPEN","headRefOid":"aaa111",
 "isDraft":false,"mergeStateStatus":"CLEAN","statusCheckRollup":[
 {"name":"lint","status":"COMPLETED","conclusion":"SUCCESS"},
 {"name":"go","status":"COMPLETED","conclusion":"SUCCESS"}]}
JSON
  cat > "$tmp/runs.json" <<'JSON'
{"workflow_runs":[{"id":9,"run_number":2,"status":"completed","conclusion":"success"},
 {"id":8,"run_number":1,"status":"completed","conclusion":"cancelled"}]}
JSON
  echo '{"total_count":2,"jobs":[{"name":"lint"},{"name":"go"}]}' > "$tmp/jobs.json"
}

edit() { # file, jq filter
  jq -c "$2" "$tmp/$1" > "$tmp/$1.new" && mv "$tmp/$1.new" "$tmp/$1"
}

failures=0
expect() { # name, exit status, text the output must contain
  local out status
  out="$(PATH="$tmp/bin:$PATH" bash "$script" 2>&1)"
  status=$?
  if [ "$status" -eq "$2" ] && [[ "$out" == *"$3"* ]]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (exit $status): $out"
    failures=$((failures + 1))
  fi
}

reset; expect "ready" 0 "github-checks: 2 passed"
reset; edit pr.json '.statusCheckRollup = []'
expect "empty check list" 1 "has no reported GitHub checks"
reset; edit pr.json 'del(.statusCheckRollup[1])'
expect "one job missing" 1 "has not reported these CI jobs: go"
reset; edit pr.json '.statusCheckRollup[1].conclusion = "FAILURE"'
expect "one failed" 1 "checks that have not passed: go=FAILURE"
reset; edit pr.json '.statusCheckRollup[1] |= (.status = "IN_PROGRESS" | .conclusion = "")'
expect "one pending" 1 "checks that have not passed: go=PENDING"
reset; edit runs.json '.workflow_runs = []'
expect "no CI run yet" 1 "has no CI run for commit aaa111 yet"
reset; edit runs.json '.workflow_runs[0] |= (.status = "in_progress" | .conclusion = null)'
expect "CI run still going" 1 "CI run 9 is in_progress, not success"
reset; edit jobs.json '.total_count = 3'
expect "job list cut short" 1 "lists 2 of 3 jobs"
reset; edit pr.json '.mergeStateStatus = "UNKNOWN"'
expect "unknown merge state" 1 "GitHub is still computing it; run the command again"
reset; edit pr.json '.mergeStateStatus = "BEHIND"'
expect "unclean merge state" 1 "merge state is BEHIND, not CLEAN"
reset; edit pr.json '.isDraft = true'
expect "draft" 1 "is still a draft"
reset; edit pr.json '.state = "MERGED" | .mergeStateStatus = "UNKNOWN"'
expect "merged PR" 1 "no open pull request found for branch task (PR #7 is MERGED)"
reset; edit pr.json '.state = "CLOSED"'
expect "closed PR" 1 "PR #7 is CLOSED"
reset; edit pr.json '.headRefOid = "bbb222"'
expect "PR head mismatch" 1 "head bbb222 does not match local HEAD aaa111"
reset; FAKE_UPSTREAM=bbb222
expect "unpushed head" 1 "push the final commit first"
reset; export SHOWMESH_PR_READY_EXPECTED_HEAD=bbb222
expect "gated head changed" 1 "changed from the gated commit bbb222"
reset; FAKE_DIRTY=" M Makefile"
expect "dirty tree" 1 "working tree is not clean"
reset; FAKE_BRANCH=main
expect "on main" 1 "refusing to check main"
reset; FAKE_BRANCH=""
expect "detached HEAD" 1 "HEAD is detached"
reset; FAKE_NO_UPSTREAM=1
expect "no upstream" 1 "branch has no upstream"
reset; FAKE_UNTRACKED="?? new-file"
expect "untracked file hidden by user setting" 1 "working tree is not clean"
reset; FAKE_FAIL="pr"
expect "pr view fails" 1 "HTTP 401: Bad credentials
pr-ready-check: could not read a pull request for branch task"
reset; FAKE_FAIL="runs"
expect "runs query fails" 1 "could not read the CI runs for commit aaa111"
reset; FAKE_FAIL="jobs"
expect "jobs query fails" 1 "could not read the jobs of CI run 9"

[ "$failures" -eq 0 ] || { echo "$failures case(s) failed"; exit 1; }
echo "all cases passed"
