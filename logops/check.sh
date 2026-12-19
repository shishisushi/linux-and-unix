#!/usr/bin/env bash
# check.sh - lightweight patrol: disk, memory, container, port, log freshness.
# Exit 0 = all good, 1 = at least one CRIT, 2 = usage.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"

usage() {
  cat <<'EOF'
用法: ./check.sh [--quiet] [--json] [--allow-absent] [--no-cooldown]

  --quiet         只输出告警，适合 cron
  --json          告警写成 JSON Lines
  --allow-absent  允许“尚未部署”，不把缺少 web 容器当 CRIT
  --no-cooldown   忽略告警冷却，立即写 alert.log
  -h, --help      显示本帮助

判定: 磁盘/内存超阈值、容器非 running/healthy、端口未监听 -> CRIT + exit 1
EOF
}

QUIET=0
JSON=0
ALLOW_ABSENT=0
NO_COOLDOWN=0
while (( $# )); do
  case "$1" in
    --quiet) QUIET=1; shift ;;
    --json) JSON=1; shift ;;
    --allow-absent) ALLOW_ABSENT=1; shift ;;
    --no-cooldown) NO_COOLDOWN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

load_env "$ROOT/.env"
: "${WEB_PORT:=8080}"
: "${DISK_THRESHOLD:=80}"
: "${MEM_THRESHOLD:=90}"
: "${LOG_FILE:=data/logs/access.log}"
: "${OUT_DIR:=out}"
: "${ALERT_COOLDOWN:=1800}"

is_uint "$DISK_THRESHOLD" || DISK_THRESHOLD=80
is_uint "$MEM_THRESHOLD" || MEM_THRESHOLD=90
is_uint "$ALERT_COOLDOWN" || ALERT_COOLDOWN=1800

mkdir -p "$ROOT/$OUT_DIR" 2>/dev/null || true
ALERT_LOG="$ROOT/$OUT_DIR/alert.log"
STATE_FILE="$ROOT/$OUT_DIR/.alert_state"
RC=0
NOW=$(date +%s)
TS=$(now_iso)

emit() {
  local level=$1 key=$2 value=$3 threshold=$4 msg=$5
  local last=0 line
  [[ "$level" == "CRIT" ]] && RC=1

  if [[ -f "$STATE_FILE" ]]; then
    last=$(awk -v k="$key" '$1 == k { print $2 }' "$STATE_FILE" | tail -n 1)
  fi
  last=${last:-0}
  if [[ $NO_COOLDOWN -eq 0 ]] && (( NOW - last < ALERT_COOLDOWN )); then
    return 0
  fi

  if [[ $JSON -eq 1 ]]; then
    local jmsg=${msg//\"/\\\"}
    line=$(printf '{"time":"%s","level":"%s","check":"%s","value":"%s","threshold":"%s","msg":"%s"}' \
      "$TS" "$level" "$key" "$value" "$threshold" "$jmsg")
  else
    line=$(printf '%s level=%s check=%s value=%s threshold=%s msg="%s"' \
      "$TS" "$level" "$key" "$value" "$threshold" "$msg")
  fi

  printf '%s\n' "$line" >> "$ALERT_LOG" 2>/dev/null || true
  [[ $QUIET -eq 1 ]] || printf '%s\n' "$line"

  if [[ $NO_COOLDOWN -eq 0 ]]; then
    {
      [[ -f "$STATE_FILE" ]] && grep -v "^${key} " "$STATE_FILE" || true
      printf '%s %s\n' "$key" "$NOW"
    } > "$STATE_FILE.tmp" 2>/dev/null && mv "$STATE_FILE.tmp" "$STATE_FILE" 2>/dev/null || true
  fi
}

ok() {
  [[ $QUIET -eq 1 ]] || printf 'OK   %-12s %s\n' "$1" "$2"
}

if ! have docker; then
  emit CRIT docker "missing" "present" "docker 未安装"
  exit "$RC"
fi
if ! docker info >/dev/null 2>&1; then
  emit CRIT docker "unreachable" "reachable" "docker 守护进程不可用"
  exit "$RC"
fi

check_disk() {
  local path=$1 key=$2 use
  use=$(df -P "$path" 2>/dev/null | awk 'NR == 2 { gsub(/%/, "", $5); print $5 }')
  if [[ -z "$use" ]]; then
    emit WARN "$key" "unknown" "$DISK_THRESHOLD" "无法读取 $path 的磁盘使用率"
    return
  fi
  if (( use > DISK_THRESHOLD )); then
    emit CRIT "$key" "$use" "$DISK_THRESHOLD" "$path 磁盘使用率 ${use}% 超过 ${DISK_THRESHOLD}%"
  else
    ok "$key" "${use}% (threshold ${DISK_THRESHOLD}%)"
  fi
}

check_disk "/" disk_root
check_disk "$ROOT" disk_repo

if have free; then
  mem_line=$(free -k 2>/dev/null | awk '/^Mem:/ { print $2, $7 }')
  mem_total=${mem_line%% *}
  mem_avail=${mem_line##* }
  if is_uint "$mem_total" && is_uint "$mem_avail" && (( mem_total > 0 )); then
    mem_use=$(( (mem_total - mem_avail) * 100 / mem_total ))
    if (( mem_use > MEM_THRESHOLD )); then
      emit CRIT mem "$mem_use" "$MEM_THRESHOLD" "内存使用率 ${mem_use}% 超过 ${MEM_THRESHOLD}%"
    else
      ok mem "${mem_use}% (threshold ${MEM_THRESHOLD}%)"
    fi
  else
    emit WARN mem "unknown" "$MEM_THRESHOLD" "无法解析 free 输出"
  fi
else
  emit WARN mem "missing" "$MEM_THRESHOLD" "缺少 free，跳过内存检查"
fi

cid=$(dc ps -q web 2>/dev/null || true)
if [[ -z "$cid" ]]; then
  if [[ $ALLOW_ABSENT -eq 1 ]]; then
    ok container "absent (allowed)"
  else
    emit CRIT container "missing" "running" "web 容器未运行（尚未部署？）"
  fi
else
  st=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$cid" 2>/dev/null || echo unknown)
  case "$st" in
    healthy|running) ok container "$st" ;;
    starting) emit WARN container "$st" "healthy" "web 容器还在启动" ;;
    *) emit CRIT container "$st" "healthy" "web 容器状态为 ${st}" ;;
  esac
fi

if have ss || have netstat; then
  if port_in_use "$WEB_PORT"; then
    ok port "${WEB_PORT} listening"
  else
    emit CRIT port "closed" "open" "端口 ${WEB_PORT} 未监听"
  fi
else
  emit WARN port "unknown" "open" "缺少 ss/netstat，跳过端口检查"
fi

log_path=$LOG_FILE
[[ "$log_path" == /* ]] || log_path="$ROOT/$log_path"
if [[ ! -e "$log_path" ]]; then
  emit WARN logfile "missing" "exists" "日志文件不存在: $log_path"
elif [[ ! -w "$log_path" ]]; then
  emit WARN logfile "readonly" "writable" "日志文件不可写: $log_path"
else
  ok logfile "$(basename "$log_path")"
fi

report_path="$ROOT/$OUT_DIR/report.md"
if [[ -f "$report_path" ]] && have find; then
  if [[ -n "$(find "$report_path" -mmin +1560 2>/dev/null)" ]]; then
    emit WARN report "stale" "26h" "报告超过 26 小时未更新"
  else
    ok report "fresh"
  fi
fi

if [[ $RC -eq 0 ]]; then
  [[ $QUIET -eq 1 ]] || log "巡检通过"
else
  [[ $QUIET -eq 1 ]] || log "巡检发现异常，详见 $ALERT_LOG"
fi
# 日志轮转：清理过期日志，保留 RETENTION_DAYS 天
RETENTION_DAYS="${RETENTION_DAYS:-7}"
LOG_DIR="$ROOT/$(dirname "$LOG_FILE")"

if [[ -d "$LOG_DIR" ]] && have find; then
  log "清理 $LOG_DIR 中超过 $RETENTION_DAYS 天的 .log 文件"
  find "$LOG_DIR" -name "*.log" -type f -mtime "+$RETENTION_DAYS" -print -delete
else
  log "日志目录 $LOG_DIR 不存在，跳过轮转"
fi

exit "$RC"
 
