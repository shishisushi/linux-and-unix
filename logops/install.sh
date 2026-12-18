#!/usr/bin/env bash
# install.sh - import a prebuilt image on an offline machine and start it.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
# source common helper function
. "$ROOT/lib/common.sh"

usage() {
  cat <<'EOF'
用法: ./install.sh --tar FILE [--sha256 FILE] [--verify-only]

  --tar FILE        docker save 出来的镜像包（.tar 或 .tar.gz）
  --sha256 FILE     sha256 校验文件；强烈建议提供
  --verify-only     只校验，不导入、不启动
  -h, --help        显示本帮助

前置: 已执行 ./init.sh 生成 .env，且本机有 docker + compose v2。
EOF
}

TAR=""
SHA=""
VERIFY_ONLY=0
while (( $# )); do
  case "$1" in
    --tar)
      (( $# >= 2 )) || { usage >&2; exit 2; }
      TAR=$2; shift 2 ;;
    --sha256)
      (( $# >= 2 )) || { usage >&2; exit 2; }
      SHA=$2; shift 2 ;;
    --verify-only) VERIFY_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

[[ -n "$TAR" ]] || { usage >&2; exit 2; }
[[ -f "$TAR" ]] || die "镜像包不存在: $TAR"
need docker sha256sum
docker compose version >/dev/null 2>&1 || die "缺少 docker compose（Compose v2）"
[[ -f "$ROOT/.env" ]] || die ".env 不存在，请先执行 ./init.sh"
load_env "$ROOT/.env"
: "${WEB_PORT:?WEB_PORT 未设置}"

if [[ -n "$SHA" ]]; then
  [[ -f "$SHA" ]] || die "校验文件不存在: $SHA"
  expected=$(awk 'NR == 1 { print $1 }' "$SHA")
  actual=$(sha256sum "$TAR" | awk '{ print $1 }')
  if [[ "$expected" != "$actual" ]]; then
    die "sha256 不匹配：期望 $expected，实际 $actual"
  fi
  log "sha256 校验通过"
else
  warn "未提供 --sha256，跳过完整性校验"
fi

if [[ $VERIFY_ONLY -eq 1 ]]; then
  log "仅校验模式，退出"
  exit 0
fi

log "导入镜像 $TAR ..."
docker load -i "$TAR"

cd "$ROOT"
log "启动容器（--no-build）..."
dc up -d --no-build --remove-orphans
if ! wait_healthy web 120; then
  die "web 未能在 120s 内变为 healthy"
fi

if have curl; then
  http_ok "http://127.0.0.1:${WEB_PORT}/healthz" || die "健康端点不可访问"
fi

log "离线安装完成"
printf '  首页: http://127.0.0.1:%s/\n' "$WEB_PORT"
printf '  报告: %s/out/report.md\n' "$ROOT"
