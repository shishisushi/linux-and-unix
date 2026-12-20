#!/usr/bin/env bash
# analyze.sh - parse nginx access logs and render report.md + CSV + dashboard.
#
# Supported input:
#   - nginx "combined" (9 fields, no $request_time)
#   - combined + "$request_time" appended as the last field
#   - .gz files (gzip -dc)
# The parser is quote-aware: request lines may be "-" or even raw TLS bytes,
# and User-Agent contains spaces.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
# import shared common functions
. "$ROOT/lib/common.sh"

usage() {
  cat <<'EOF'
用法: ./analyze.sh --log FILE [--top N] [--out DIR] [--quiet] [--clean]

  --log FILE   必填；nginx combined 日志，支持 .gz
  --top N      TOP 表行数，默认 10（1-100）
  --out DIR    输出目录，默认 out
  --quiet      只输出错误
  --clean      删除上次的 .facts.tsv 后再跑
  -h, --help   显示本帮助

输出: report.md、summary.csv、top_urls.csv、top_pages.csv、top_404.csv、
      status.csv、hourly.csv、index.html（看板）、.facts.tsv（事实表）
退出码: 0 成功 / 2 用法 / 3 输入 / 4 格式 / 5 输出
EOF
}

LOG=""
TOP="${TOP_N:-10}"
OUT="${OUT_DIR:-out}"
QUIET=0
CLEAN=0

while (( $# )); do
  case "$1" in
    --log)
      (( $# >= 2 )) || { usage >&2; exit 2; }
      LOG=$2; shift 2 ;;
    --top)
      (( $# >= 2 )) || { usage >&2; exit 2; }
      TOP=$2; shift 2 ;;
    --out)
      (( $# >= 2 )) || { usage >&2; exit 2; }
      OUT=$2; shift 2 ;;
    --quiet) QUIET=1; shift ;;
    --clean) CLEAN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

[[ -n "$LOG" ]] || { usage >&2; exit 2; }
if ! ( is_uint "$TOP" && (( TOP >= 1 && TOP <= 100 )) ); then
  err "--top 必须是 1-100 的整数"
  exit 2
fi

[[ -e "$LOG" ]] || { err "日志不存在: $LOG"; exit 3; }
[[ -r "$LOG" && -s "$LOG" ]] || { err "日志不可读或为空: $LOG"; exit 3; }
if [[ "$LOG" == *.gz ]]; then need gzip; fi
need awk sed sort uniq head cut wc tr
mkdir -p -- "$OUT" || { err "无法创建输出目录: $OUT"; exit 5; }
[[ -w "$OUT" ]] || { err "输出目录不可写: $OUT"; exit 5; }
[[ $CLEAN -eq 1 ]] && rm -f -- "$OUT/.facts.tsv"

TMPDIR_RUN=$(mktemp -d "${TMPDIR:-/tmp}/logops.XXXXXX")
cleanup() { rm -rf -- "$TMPDIR_RUN"; }
trap cleanup EXIT

FACTS_TMP="$TMPDIR_RUN/facts.tsv"
SKIP_FILE="$TMPDIR_RUN/skipped"
BAD_FILE="$TMPDIR_RUN/bad-requests"

stream_log() {
  if [[ "$LOG" == *.gz ]]; then gzip -dc -- "$LOG"; else cat -- "$LOG"; fi
}

[[ $QUIET -eq 1 ]] || log "解析 $LOG ..."

# Facts columns (tab separated):
#   1 ip  2 date(dd/Mon/yyyy)  3 hour  4 method  5 path  6 status
#   7 bytes  8 request_time  9 timezone  10 timestamp  11 kind
stream_log | awk -v skipfile="$SKIP_FILE" -v badfile="$BAD_FILE" '
BEGIN { OFS = "\t"; skip = 0; bad = 0 }
{
  if ($0 ~ /^[[:space:]]*$/) { skip++; next }
  n = split($0, q, "\"")
  if (n < 3) { skip++; next }

  head = q[1]; req = q[2]; tail = q[3]
  ip = head
  sub(/[[:space:]].*/, "", ip)
  if (ip == "") { skip++; next }

  p = index(head, "[")
  if (!p) { skip++; next }
  t = substr(head, p + 1)
  p = index(t, "]")
  if (!p) { skip++; next }
  t = substr(t, 1, p - 1)

  nt = split(t, tt, /[[:space:]]+/)
  if (nt < 1) { skip++; next }
  ts = tt[1]
  tz = (nt >= 2 ? tt[2] : "-")
  if (length(ts) != 20) { skip++; next }

  date = substr(ts, 1, 11)
  hour = substr(ts, 13, 2)
  if (hour !~ /^[0-9][0-9]$/) { skip++; next }

  sub(/^[[:space:]]+/, "", tail)
  nb = split(tail, a, /[[:space:]]+/)
  if (nb < 2) { skip++; next }
  status = a[1]
  bytes  = a[2]
  if (status !~ /^[0-9][0-9][0-9]$/) { skip++; next }
  if (bytes !~ /^[0-9]+$/) bytes = 0

  method = "-"; path = "-"; kind = "bad"
  if (req ~ /^(GET|HEAD|POST|PUT|DELETE|OPTIONS|PATCH|TRACE|CONNECT|PRI) [^ ]+ HTTP\/[0-9.]+$/) {
    kind = "http"
    split(req, r, /[ ]+/)
    method = r[1]
    path = r[2]
    if (path ~ /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//) { kind = "abs"; path = "-" }  # absolute-form
    else if (path == "*") { kind = "pri"; path = "-" }                       # PRI * HTTP/2.0
    sub(/\?.*/, "", path)                                    # query is not part of the page key
    if (path ~ /\\x/ || path ~ /[[:cntrl:]]/) path = "-"     # never put binary into TOP
  } else {
    bad++
    if (bad <= 3) print substr($0, 1, 160) > badfile
  }

  rt = $NF
  if (rt !~ /^[0-9]+([.][0-9]+)?$/) rt = ""

  print ip, date, hour, method, path, status, bytes, rt, tz, ts, kind
}
END { print skip > skipfile }
' > "$FACTS_TMP"

skipped=$(cat "$SKIP_FILE" 2>/dev/null || echo 0)
skipped=${skipped:-0}
parsed=$(wc -l < "$FACTS_TMP" | tr -d ' ')
total=$((parsed + skipped))

if (( total == 0 )); then
  err "日志为空或没有任何一行可解析: $LOG"
  exit 3
fi
if (( parsed == 0 )); then
  err "没有可解析的行，请确认这是 nginx combined 日志（含 \"request\" 与状态码）"
  exit 4
fi
if (( parsed * 2 < total )); then
  err "解析成功率低于 50%：解析 $parsed 行、跳过 $skipped 行；请检查日志格式"
  exit 4
fi

invalid=$(awk -F'\t' '$11 == "bad" { n++ } END { print n + 0 }' "$FACTS_TMP")
valid_http=$((parsed - invalid))
non_page=$(awk -F'\t' '$5 == "-" { n++ } END { print n + 0 }' "$FACTS_TMP")
absolute=$(awk -F'\t' '$11 == "abs" { n++ } END { print n + 0 }' "$FACTS_TMP")
pri_requests=$(awk -F'\t' '$11 == "pri" { n++ } END { print n + 0 }' "$FACTS_TMP")
unique_ips=$(cut -f1 "$FACTS_TMP" | sort -u | wc -l | tr -d ' ')
total_bytes=$(awk -F'\t' '{ s += $7 } END { printf "%.0f", s }' "$FACTS_TMP")
log_tz=$(cut -f9 "$FACTS_TMP" | sort | uniq -c | sort -k1,1nr -k2,2 | awk 'NR == 1 { print $2 }')
log_tz=${log_tz:--}
first_ts=$(head -n 1 "$FACTS_TMP" | cut -f10)
last_ts=$(tail -n 1 "$FACTS_TMP" | cut -f10)
rt_count=$(awk -F'\t' '$8 != "" { n++ } END { print n + 0 }' "$FACTS_TMP")
if (( rt_count > 0 )); then
  log_format="combined+rt"
  request_time_available=1
else
  log_format="combined"
  request_time_available=0
fi
version=$(project_version)
generated_at=$(now_iso)
host_name=$(hostname 2>/dev/null || echo unknown)
log_size=$(wc -c < "$LOG" | tr -d ' ')

# ---- aggregations -----------------------------------------------------------
STATUS_FILE="$TMPDIR_RUN/status.txt"
awk -F'\t' '{ c[$6]++ } END { for (k in c) printf "%s\t%d\n", k, c[k] }' "$FACTS_TMP" \
  | sort -k1,1n > "$STATUS_FILE"

status_count() {
  awk -F'\t' -v s="$1" '$1 == s && !shown { print $2; shown = 1 }' "$STATUS_FILE"
}
status_class() {
  awk -F'\t' -v c="$1" 'substr($1, 1, 1) == c { n += $2 } END { print n + 0 }' "$STATUS_FILE"
}
s2=$(status_class 2)
s3=$(status_class 3)
s4=$(status_class 4)
s5=$(status_class 5)

HOURLY_FILE="$TMPDIR_RUN/hourly.txt"
awk -F'\t' '{ c[$3]++ } END { for (h = 0; h < 24; h++) { k = sprintf("%02d", h); printf "%s\t%d\n", k, c[k] + 0 } }' \
  "$FACTS_TMP" > "$HOURLY_FILE"
peak_line=$(sort -k2,2nr "$HOURLY_FILE" | awk 'NR == 1')
peak_hour_label=$(printf '%s' "$peak_line" | cut -f1)
peak_hour=$((10#$peak_hour_label))
peak_hour_requests=$(printf '%s' "$peak_line" | cut -f2)

# top table helper: mode = all | pages | 404
write_top_raw() {
  local mode=$1 out=$2
  case "$mode" in
    all)
      awk -F'\t' '$5 != "-" { hits[$5]++; seen[$5 SUBSEP $1] = 1 }
        END {
          for (k in seen) { split(k, p, SUBSEP); u[p[1]]++ }
          for (x in hits) printf "%d\t%s\t%d\n", hits[x], x, u[x] + 0
        }' "$FACTS_TMP" ;;
    pages)
      awk -F'\t' '$5 != "-" && $6 == "200" { hits[$5]++; seen[$5 SUBSEP $1] = 1 }
        END {
          for (k in seen) { split(k, p, SUBSEP); u[p[1]]++ }
          for (x in hits) printf "%d\t%s\t%d\n", hits[x], x, u[x] + 0
        }' "$FACTS_TMP" ;;
    404)
      awk -F'\t' '$5 != "-" && $6 == "404" { hits[$5]++; seen[$5 SUBSEP $1] = 1 }
        END {
          for (k in seen) { split(k, p, SUBSEP); u[p[1]]++ }
          for (x in hits) printf "%d\t%s\t%d\n", hits[x], x, u[x] + 0
        }' "$FACTS_TMP" ;;
  esac | sort -k1,1nr -k2,2 > "$out.sorted"
  head -n "$TOP" "$out.sorted" > "$out"
  rm -f -- "$out.sorted"
}

TOP_ALL="$TMPDIR_RUN/top-all.txt"
TOP_PAGES="$TMPDIR_RUN/top-pages.txt"
TOP_404="$TMPDIR_RUN/top-404.txt"
write_top_raw all "$TOP_ALL"
write_top_raw pages "$TOP_PAGES"
write_top_raw 404 "$TOP_404"

top_first() { head -n 1 "$1" | cut -f"$2"; }
top_url=$(top_first "$TOP_ALL" 2); top_url=${top_url:--}
top_url_hits=$(top_first "$TOP_ALL" 1); top_url_hits=${top_url_hits:-0}
top_page=$(top_first "$TOP_PAGES" 2); top_page=${top_page:--}
top_page_hits=$(top_first "$TOP_PAGES" 1); top_page_hits=${top_page_hits:-0}
top_404=$(top_first "$TOP_404" 2); top_404=${top_404:--}
top_404_hits=$(top_first "$TOP_404" 1); top_404_hits=${top_404_hits:-0}

FIVEXX_FILE="$TMPDIR_RUN/5xx.txt"
awk -F'\t' '$6 ~ /^5/ { k = $6 " " $5; c[k]++ }
  END { for (x in c) printf "%d\t%s\n", c[x], x }' "$FACTS_TMP" \
  | sort -k1,1nr -k2,2 > "$FIVEXX_FILE"

INVALID_STATUS_FILE="$TMPDIR_RUN/invalid-status.txt"
awk -F'\t' '$4 == "-" { c[$6]++ } END { for (k in c) printf "%s\t%d\n", k, c[k] }' "$FACTS_TMP" \
  | sort -k1,1n > "$INVALID_STATUS_FILE"

suspicious=$(awk -F'\t' 'tolower($5) ~ /(wp-|\.php|\.env|\.git|admin|shell|phpmyadmin|cgi|sdk)/ { n++ } END { print n + 0 }' "$FACTS_TMP")

# request time
avg_rt="n/a"
p95_rt="n/a"
if (( rt_count > 0 )); then
  RT_FILE="$TMPDIR_RUN/rt.txt"
  awk -F'\t' '$8 != "" { print $8 }' "$FACTS_TMP" | sort -n > "$RT_FILE"
  avg_rt=$(awk '{ s += $1 } END { if (NR) printf "%.1f", s / NR * 1000; else print "n/a" }' "$RT_FILE")
  p95_rt=$(awk -v n="$rt_count" 'NR == int((n * 95 + 99) / 100) { printf "%.1f", $1 * 1000; found = 1; exit } END { if (!found) print "n/a" }' "$RT_FILE")
fi

# ---- CSV writers ------------------------------------------------------------
bom() { printf '\xEF\xBB\xBF'; }

write_top_csv() {
  local raw=$1 file=$2 rank=0 count url uips pct
  {
    bom
    printf 'rank,url,hits,share_pct,unique_ips\n'
    while IFS=$'\t' read -r count url uips; do
      rank=$((rank + 1))
      pct=$(awk -v c="$count" -v t="$parsed" 'BEGIN { printf "%.2f", c * 100 / t }')
      printf '%d,%s,%d,%s,%d\n' "$rank" "$(csv_escape "$url")" "$count" "$pct" "$uips"
    done < "$raw"
  } > "$file"
}

{
  bom
  printf 'metric,value\n'
  csv_kv() { printf '%s,%s\n' "$(csv_escape "$1")" "$(csv_escape "$2")"; }
  csv_kv generated_at "$generated_at"
  csv_kv log_file "$LOG"
  csv_kv log_size_bytes "$log_size"
  csv_kv log_format "$log_format"
  csv_kv log_timezone "$log_tz"
  csv_kv total_lines "$total"
  csv_kv parsed_lines "$parsed"
  csv_kv skipped_lines "$skipped"
  csv_kv request_time_available "$request_time_available"
  csv_kv total_requests "$parsed"
  csv_kv valid_http_requests "$valid_http"
  csv_kv invalid_requests "$invalid"
  csv_kv non_page_requests "$non_page"
  csv_kv absolute_form_requests "$absolute"
  csv_kv pri_requests "$pri_requests"
  csv_kv unique_ips "$unique_ips"
  csv_kv top_url "$top_url"
  csv_kv top_url_hits "$top_url_hits"
  csv_kv top_page "$top_page"
  csv_kv top_page_hits "$top_page_hits"
  csv_kv status_2xx "$s2"
  csv_kv status_3xx "$s3"
  csv_kv status_4xx "$s4"
  csv_kv status_5xx "$s5"
  csv_kv peak_hour "$peak_hour"
  csv_kv peak_hour_requests "$peak_hour_requests"
  csv_kv total_bytes "$total_bytes"
  csv_kv avg_rt_ms "$avg_rt"
  csv_kv p95_rt_ms "$p95_rt"
  csv_kv suspicious_requests "$suspicious"
} > "$TMPDIR_RUN/summary.csv"

write_top_csv "$TOP_ALL" "$TMPDIR_RUN/top_urls.csv"
write_top_csv "$TOP_PAGES" "$TMPDIR_RUN/top_pages.csv"
write_top_csv "$TOP_404" "$TMPDIR_RUN/top_404.csv"

{
  bom
  printf 'status,count,share_pct\n'
  while IFS=$'\t' read -r st cnt; do
    printf '%s,%d,%s\n' "$st" "$cnt" "$(awk -v c="$cnt" -v t="$parsed" 'BEGIN { printf "%.2f", c * 100 / t }')"
  done < "$STATUS_FILE"
} > "$TMPDIR_RUN/status.csv"

{
  bom
  printf 'hour,requests,share_pct\n'
  while IFS=$'\t' read -r h cnt; do
    printf '%s,%d,%s\n' "$h" "$cnt" "$(awk -v c="$cnt" -v t="$parsed" 'BEGIN { printf "%.2f", c * 100 / t }')"
  done < "$HOURLY_FILE"
} > "$TMPDIR_RUN/hourly.csv"

# ---- report.md --------------------------------------------------------------
md_escape() { printf '%s' "$1" | sed 's/|/\\|/g'; }
pct_of() { awk -v c="$1" -v t="$parsed" 'BEGIN { printf "%.2f", c * 100 / t }'; }

write_top_md() {
  local raw=$1 rank=0 count url uips
  if [[ ! -s "$raw" ]]; then
    printf '无数据。\n\n'
    return
  fi
  printf '| 排名 | URL | 次数 | 占比 | 独立 IP |\n|---:|---|---:|---:|---:|\n'
  while IFS=$'\t' read -r count url uips; do
    rank=$((rank + 1))
    printf -- "%d | '%s' | %d | %s%% | %d |\n" "$rank" "$(md_escape "$url")" "$count" "$(pct_of "$count")" "$uips"
  done < "$raw"
}

{
  printf '# 站点访问分析报告\n\n'
  printf -- '- 生成时间: %s\n' "$generated_at"
  printf -- "- 日志文件：'%s' (%s bytes) \n" "$LOG" "$log_size"
  printf -- '- 日志格式: %s / 时区: %s\n' "$log_format" "$log_tz"
  printf -- '- 总行数: %d（解析 %d，跳过 %d）\n' "$total" "$parsed" "$skipped"
  printf -- '- 非 HTTP 请求行: %d；absolute-form: %d；PRI: %d\n' "$invalid" "$absolute" "$pri_requests"
  printf -- '- 时间范围: %s → %s\n' "$first_ts" "$last_ts"
  printf -- '- 主机: %s / 版本: %s\n\n' "$host_name" "$version"

  printf '## 1. 核心指标\n\n'
  printf '| 指标 | 数值 |\n|---|---:|\n'
  printf '| 总请求数 | %d |\n' "$parsed"
  printf '| 合法 HTTP 请求 | %d |\n' "$valid_http"
  printf '| 非 HTTP 请求 | %d |\n' "$invalid"
  printf '| 独立 IP | %d |\n' "$unique_ips"
  printf "| TOP URL | '%s' (%d 次)  |\n" "$(md_escape "$top_url")" "$top_url_hits"
  printf "| TOP 200 页面 | '%s' (%d 次) |\n" "$(md_escape "$top_page")" "$top_page_hits"
  printf '| 5xx | %d |\n' "$s5"
  printf '| 峰值小时 | %02d 点（%d 次，%s%%） |\n' "$peak_hour" "$peak_hour_requests" "$(pct_of "$peak_hour_requests")"
  printf '| 总流量 | %s（%d bytes） |\n' "$(human_bytes "$total_bytes")" "$total_bytes"
  printf '| 平均响应时间 | %s |\n' "$avg_rt"
  printf '| P95 响应时间 | %s |\n\n' "$p95_rt"

  printf '## 2. TOP 页面与 404\n\n'
  printf '### 2.1 TOP 200 页面\n\n'
  write_top_md "$TOP_PAGES"
  printf '\n### 2.2 TOP 404（扫描/坏链）\n\n'
  write_top_md "$TOP_404"

  printf '\n## 3. 状态码分布\n\n'
  printf '| 状态码 | 次数 | 占比 |\n|---:|---:|---:|\n'
  while IFS=$'\t' read -r st cnt; do
    printf '| %s | %d | %s%% |\n' "$st" "$cnt" "$(pct_of "$cnt")"
  done < "$STATUS_FILE"
  printf '\n按类: 2xx %d / 3xx %d / 4xx %d / 5xx %d\n\n' "$s2" "$s3" "$s4" "$s5"

  printf '## 4. 5xx 明细\n\n'
  if (( s5 == 0 )); then
    printf '本期 0 条 5xx。\n\n'
  else
    printf '| 次数 | 状态码 | URL |\n|---:|---:|---|\n'
    while IFS=$'\t' read -r cnt key; do
      printf "| %d | %s | '%s' |\n" "$cnt" "${key%% *}" "$(md_escape "${key#* }")"
    done < "$FIVEXX_FILE"
    printf '\n'
  fi

  printf '## 5. 访问时段分布\n\n'
  printf '| 小时 | 请求 | 占比 | 柱状 |\n|---:|---:|---:|---|\n'
  max_h=$(sort -k2,2nr "$HOURLY_FILE" | awk 'NR == 1 { print $2 }')
  awk -F'\t' -v max="$max_h" -v t="$parsed" '{
    w = (max > 0) ? int($2 / max * 40 + 0.5) : 0
    printf "| %s | %d | %.2f%% | `%s` |\n", $1, $2, $2 * 100 / t, substr("########################################", 1, w)
  }' "$HOURLY_FILE"
  printf '\n峰值: %02d 点，%d 次（%s%%）。\n\n' "$peak_hour" "$peak_hour_requests" "$(pct_of "$peak_hour_requests")"

  printf '## 6. 流量与响应时间\n\n'
  printf -- '- 总流量: %s（%d bytes），平均 %s bytes/请求\n' "$(human_bytes "$total_bytes")" "$total_bytes" \
    "$(awk -v b="$total_bytes" -v n="$parsed" 'BEGIN { if (n) printf "%.1f", b / n; else print "0" }')"
  if (( request_time_available == 0 )); then
    printf -- '- 平均 P95 响应时间：n/a（日志没有 %s）\n\n' '`request_time`'

  else
    printf -- '- 平均响应时间: %s ms；P95: %s ms（基于 %d 条样本）\n\n' "$avg_rt" "$p95_rt" "$rt_count"
  fi

  printf '## 7. 数据质量\n\n'
  printf '| 项 | 数量 |\n|---|---:|\n'
  printf '| 总行数 | %d |\n' "$total"
  printf '| 可解析 | %d |\n' "$parsed"
  printf '| 跳过（结构不完整） | %d |\n' "$skipped"
  printf '| 非 HTTP 请求行 | %d |\n' "$invalid"
  printf '| absolute-form 请求 | %d |\n' "$absolute"
  printf '| PRI 请求 | %d |\n' "$pri_requests"
  printf '| 非页面请求（含 invalid/absolute/PRI） | %d |\n' "$non_page"
  printf '| 疑似扫描请求（启发式，全部状态） | %d |\n\n' "$suspicious"
  printf '非 HTTP 状态码分布: '
  if [[ -s "$INVALID_STATUS_FILE" ]]; then
    awk -F'\t' '{ printf "%s=%s ", $1, $2 }' "$INVALID_STATUS_FILE"
    printf '\n\n'
  else
    printf '无\n\n'
  fi
  if [[ -s "$BAD_FILE" ]]; then
    printf '前 3 条非 HTTP 样例（截断、转义显示）:\n\n```text\n'
    sed -n '1,3p' "$BAD_FILE" | sed 's/|/\\|/g'
    printf '```\n\n'
  fi

  printf '## 8. 复现方式\n\n```bash\n'
  printf './analyze.sh --log %q --top %d --out %q\n' "$LOG" "$TOP" "$OUT"
  printf '```\n'
} > "$TMPDIR_RUN/report.md"

if [[ -f "$ROOT/templates/dashboard.html" ]]; then
  cp -- "$ROOT/templates/dashboard.html" "$TMPDIR_RUN/index.html"
else
  warn "缺少 templates/dashboard.html，跳过看板"
fi

# ---- publish atomically -----------------------------------------------------
for f in report.md summary.csv top_urls.csv top_pages.csv top_404.csv status.csv hourly.csv index.html; do
  if [[ -f "$TMPDIR_RUN/$f" ]]; then mv -f -- "$TMPDIR_RUN/$f" "$OUT/$f"; fi
done
mv -f -- "$FACTS_TMP" "$OUT/.facts.tsv"

[[ $QUIET -eq 1 ]] || {
  log "完成: $OUT/report.md"
  log "完成: $OUT/summary.csv（总请求 $parsed，独立 IP $unique_ips，5xx $s5）"
}
