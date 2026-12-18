#!/usr/bin/env bash
# tests/run.sh - golden tests for analyze.sh.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../lib/common.sh
# source 引入公共函数库 common.sh,提供通用工具函数
source "$ROOT/lib/common.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/logops-test.XXXXXX")
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

FAIL=0

get_metric() {
  awk -F, -v k="$2" '$1 == k { print $2; exit }' "$1"
}

check_metrics() {
  local summary=$1 expected=$2 label=$3 key want got
  while IFS='=' read -r key want; do
    [[ -n "$key" ]] || continue
    got=$(get_metric "$summary" "$key")
    if [[ "$got" != "$want" ]]; then
      printf 'FAIL %-8s %-24s want=%s got=%s\n' "$label" "$key" "$want" "$got" >&2
      FAIL=$((FAIL + 1))
    fi
  done < "$expected"
  [[ $FAIL -eq 0 ]] && printf 'ok   %s\n' "$label"
}

expect_exit() {
  local want=$1 label=$2
  shift 2
  set +e
  "$@" >/dev/null 2>&1
  local got=$?
  set -e
  if [[ "$got" != "$want" ]]; then
    printf 'FAIL %-8s exit want=%s got=%s\n' "$label" "$want" "$got" >&2
    FAIL=$((FAIL + 1))
  else
    printf 'ok   %s (exit %s)\n' "$label" "$got"
  fi
}

printf '== tiny fixture ==\n'
bash "$ROOT/analyze.sh" --log "$ROOT/tests/fixtures/tiny.log" --top 5 --out "$TMP/tiny" --quiet
check_metrics "$TMP/tiny/summary.csv" "$ROOT/tests/expected/tiny.metrics" tiny

printf '== tiny fixture (.gz) ==\n'
gzip -c "$ROOT/tests/fixtures/tiny.log" > "$TMP/tiny.log.gz"
bash "$ROOT/analyze.sh" --log "$TMP/tiny.log.gz" --top 5 --out "$TMP/tiny-gz" --quiet
check_metrics "$TMP/tiny-gz/summary.csv" "$ROOT/tests/expected/tiny.metrics" tiny-gz

printf '== real access.log ==\n'
bash "$ROOT/analyze.sh" --log "$ROOT/data/samples/access.log" --top 10 --out "$TMP/access" --quiet
check_metrics "$TMP/access/summary.csv" "$ROOT/tests/expected/access.metrics" access

printf '== CLI contract ==\n'
expect_exit 0 "help" bash "$ROOT/analyze.sh" --help
expect_exit 2 "no-args" bash "$ROOT/analyze.sh"
expect_exit 2 "bad-top" bash "$ROOT/analyze.sh" --log "$ROOT/tests/fixtures/tiny.log" --top 0
expect_exit 3 "missing-log" bash "$ROOT/analyze.sh" --log "$TMP/nope.log"

if [[ -f "$TMP/access/report.md" ]] && grep -q '本期 0 条 5xx' "$TMP/access/report.md"; then
  printf 'ok   access report has 0 5xx section\n'
else
  printf 'FAIL access report missing 0 5xx section\n' >&2
  FAIL=$((FAIL + 1))
fi

if [[ -f "$TMP/tiny/index.html" ]] && grep -q 'logops' "$TMP/tiny/index.html"; then
  printf 'ok   dashboard copied\n'
else
  printf 'FAIL dashboard missing\n' >&2
  FAIL=$((FAIL + 1))
fi

if [[ $FAIL -ne 0 ]]; then
  printf '\n%d test(s) failed\n' "$FAIL" >&2
  exit 1
fi
printf '\nall tests passed\n'
