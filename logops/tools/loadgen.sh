#!/usr/bin/env bash
# loadgen.sh - generate demo traffic against the nginx site.
# No external dependencies beyond curl; status codes 404/302 are intentional.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/common.sh
# load shared common helper functions
. "$ROOT/lib/common.sh"

usage() {
  cat <<'EOF'
用法: ./tools/loadgen.sh [--url URL] [--requests N] [--quiet]

  --url URL       站点根地址，默认 http://127.0.0.1:8080
  --requests N    请求数，默认 300（1-10000）
  --quiet         不打印进度
  -h, --help      显示本帮助
EOF
}

URL="http://127.0.0.1:8080"
REQUESTS=300
QUIET=0
while (( $# )); do
  case "$1" in
    --url)
      (( $# >= 2 )) || { usage >&2; exit 2; }
      URL=$2; shift 2 ;;
    --requests)
      (( $# >= 2 )) || { usage >&2; exit 2; }
      REQUESTS=$2; shift 2 ;;
    --quiet) QUIET=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

if ! ( is_uint "$REQUESTS" && (( REQUESTS >= 1 && REQUESTS <= 10000 )) ); then
  err "--requests 必须是 1-10000 的整数"
  exit 2
fi

URL=${URL%/}
need curl

paths=(
  "/"
  "/courses/"
  "/courses/unix.html"
  "/courses/shell.html"
  "/courses/docker.html"
  "/courses/network.html"
  "/news/"
  "/news/2026-12-01.html"
  "/download/"
  "/about.html"
  "/assets/css/site.css"
  "/assets/js/app.js"
  "/assets/img/logo.svg"
  "/old-index.html"
  "/courses/old.html"
  "/news/2025-06-01.html"
  "/missing"
)

[[ $QUIET -eq 1 ]] || log "生成 $REQUESTS 条演示流量 -> $URL"
i=0
while (( i < REQUESTS )); do
  p=${paths[$((i % ${#paths[@]}))]}
  curl -sS --max-time 5 -o /dev/null "$URL$p" 2>/dev/null || true
  i=$((i + 1))
  if [[ $QUIET -eq 0 ]] && (( i % 50 == 0 )); then
    printf '  ... %d/%d\n' "$i" "$REQUESTS"
  fi
done

[[ $QUIET -eq 1 ]] || log "完成：$REQUESTS 条请求（含 302/404 样本）"
