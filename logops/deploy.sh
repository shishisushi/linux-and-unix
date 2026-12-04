#!/usr/bin/env bash
# deploy.sh - build, start, wait for healthy, smoke test, then analyze.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"

usage() {
  cat <<'EOF'
用法: ./deploy.sh [--no-build] [--demo] [--keep] [--timeout N]

  --no-build    跳过构建，直接使用已加载镜像（离线包场景）
  --demo        部署后生成 300 条演示流量再分析，保证报告非空
  --keep        失败时不执行 compose down，保留现场
  --timeout N   健康等待秒数，默认 120（10-600）
  -h, --help    显示本帮助
EOF
}

NO_BUILD=0
DEMO=0
KEEP=0
TIMEOUT=120
while (( $# )); do
  case "$1" in
    --no-build) NO_BUILD=1; shift ;;
    --demo) DEMO=1; shift ;;
    --keep) KEEP=1; shift ;;
    --timeout)
      (( $# >= 2 )) || { usage >&2; exit 2; }
      TIMEOUT=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
is_uint "$TIMEOUT" && (( TIMEOUT >= 10 && TIMEOUT <= 600 )) || { err "--timeout 必须是 10-600 的整数"; exit 2; }

need docker
docker compose version >/dev/null 2>&1 || die "缺少 docker compose（Compose v2）"
[[ -f "$ROOT/.env" ]] || die ".env 不存在，请先执行 ./init.sh"
load_env "$ROOT/.env"
: "${WEB_PORT:?WEB_PORT 未设置}"
: "${TOP_N:=10}"
: "${LOG_FILE:=data/logs/access.log}"
: "${OUT_DIR:=out}"

cd "$ROOT"

on_error() {
  local rc=$? line=$1
  err "部署失败（line $line, exit $rc）"
  dc logs --tail=80 web 2>/dev/null || true
  if [[ $KEEP -eq 0 ]]; then
    dc down --remove-orphans 2>/dev/null || true
  else
    warn "--keep 已指定，保留当前容器便于排查"
  fi
  exit 1
}
trap 'on_error $LINENO' ERR

log "校验 compose 配置 ..."
dc config -q

if port_in_use "$WEB_PORT"; then
  cid=$(dc ps -q web 2>/dev/null || true)
  if [[ -z "$cid" ]]; then
    die "端口 $WEB_PORT 已被其他进程占用，请修改 .env 的 WEB_PORT"
  fi
fi

if [[ $NO_BUILD -eq 0 ]]; then
  log "构建镜像 logops-web:1.0 ..."
  dc build
else
  log "跳过构建（--no-build）"
fi

log "启动容器 ..."
dc up -d --remove-orphans

log "等待 web healthy（最多 ${TIMEOUT}s）..."
if ! wait_healthy web "$TIMEOUT"; then
  die "web 在 ${TIMEOUT}s 内没有变为 healthy"
fi

log "校验挂载的 nginx 配置并 reload ..."
dc exec -T web nginx -t
dc exec -T web nginx -s reload
if ! wait_healthy web 30; then
  die "reload 后 web 未能恢复 healthy"
fi

if have curl; then
  log "冒烟检查 ..."
  http_ok "http://127.0.0.1:${WEB_PORT}/healthz" || die "健康端点不可访问"
  http_ok "http://127.0.0.1:${WEB_PORT}/" || die "首页不可访问"
else
  warn "缺少 curl，跳过 HTTP 冒烟检查"
fi

if [[ $DEMO -eq 1 ]]; then
  log "生成演示流量（300 条）..."
  bash "$ROOT/tools/loadgen.sh" --url "http://127.0.0.1:${WEB_PORT}" --requests 300
fi

log_path=$LOG_FILE
[[ "$log_path" == /* ]] || log_path="$ROOT/$log_path"
out_path=$OUT_DIR
[[ "$out_path" == /* ]] || out_path="$ROOT/$out_path"
if [[ -s "$log_path" ]] && (( $(wc -l < "$log_path") > 0 )); then
  log "分析日志 $log_path ..."
  bash "$ROOT/analyze.sh" --log "$log_path" --top "$TOP_N" --out "$out_path"
else
  warn "暂无访问日志，跳过分析；可运行 ./deploy.sh --demo 或 tools/loadgen.sh"
fi

log "部署完成"
printf '  首页: http://127.0.0.1:%s/\n' "$WEB_PORT"
printf '  看板: http://127.0.0.1:%s/report/\n' "$WEB_PORT"
printf '  报告: %s/report.md\n' "$out_path"
printf '  巡检: ./check.sh\n'
