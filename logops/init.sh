#!/usr/bin/env bash
# init.sh - idempotent bootstrap for logops.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"

usage() {
  cat <<'EOF'
用法: ./init.sh [--force] [--with-sample] [--install-cron] [--check]

  --force         备份并重新生成 .env（会换随机密码）
  --with-sample   若 data/logs/access.log 为空，导入 data/samples/access.log
  --install-cron  把 conf/logops.cron 渲染后安装到当前用户 crontab
  --check         只做依赖与目录检查，不写文件
  -h, --help      显示本帮助
EOF
}

FORCE=0
WITH_SAMPLE=0
INSTALL_CRON=0
CHECK_ONLY=0

while (( $# )); do
  case "$1" in
    --force) FORCE=1; shift ;;
    --with-sample) WITH_SAMPLE=1; shift ;;
    --install-cron) INSTALL_CRON=1; shift ;;
    --check) CHECK_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

for c in bash awk sed grep sort gzip; do need "$c"; done
have docker || die "缺少依赖: docker"
docker compose version >/dev/null 2>&1 || die "缺少 docker compose（Compose v2）"
have curl || warn "缺少 curl：deploy.sh 的冒烟检查会跳过"
have ss || warn "缺少 ss：端口探测会退回默认值"

[[ -f "$ROOT/.env.example" ]] || die "缺少 .env.example"
[[ -f "$ROOT/conf/nginx.conf" ]] || die "缺少 conf/nginx.conf"
[[ -f "$ROOT/conf/default.conf" ]] || die "缺少 conf/default.conf"
[[ -f "$ROOT/conf/logops.cron" ]] || die "缺少 conf/logops.cron"

if [[ $CHECK_ONLY -eq 1 ]]; then
  log "依赖检查通过"
  exit 0
fi

cd "$ROOT"
mkdir -p data/logs data/samples out
chmod 0775 data/logs out 2>/dev/null || true

# nginx runs as UID 101 in the image. Pre-create the files so a bind mount
# does not require sudo: 0666 lets UID 101 append without owning the directory.
for f in access error; do
  if [[ ! -e "data/logs/$f.log" ]]; then
    : > "data/logs/$f.log"
    chmod 0666 "data/logs/$f.log" 2>/dev/null || true
  fi
done
[[ -f data/logs/.gitkeep ]] || : > data/logs/.gitkeep

rand_hex() {
  if have openssl; then
    openssl rand -hex 16
  else
    od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
  fi
}

if [[ -f .env && $FORCE -eq 0 ]]; then
  log ".env 已存在，跳过（要重建请用 --force）"
else
  if [[ -f .env ]]; then
    backup_file .env
    log "已备份旧 .env"
  fi
  cp .env.example .env
  port=$(pick_port 8080 8090 || true)
  [[ -n "$port" ]] || die "8080-8090 都被占用，请手动修改 .env 的 WEB_PORT"
  root_pw=$(rand_hex)
  user_pw=$(rand_hex)
  # These keys are generated locally, never baked into the image.
  sed -i "s/^WEB_PORT=.*/WEB_PORT=$port/" .env
  sed -i "s/__MYSQL_ROOT_PASSWORD__/$root_pw/; s/__MYSQL_PASSWORD__/$user_pw/" .env
  chmod 600 .env 2>/dev/null || true
  log "已生成 .env（WEB_PORT=$port，密码随机）"
fi

# shellcheck disable=SC1091
load_env "$ROOT/.env"
: "${WEB_PORT:?WEB_PORT 未设置}"
: "${LOG_FILE:=data/logs/access.log}"
: "${TOP_N:=10}"

if [[ $WITH_SAMPLE -eq 1 ]]; then
  if [[ -s data/logs/access.log ]]; then
    log "data/logs/access.log 已有内容，跳过样例导入"
  elif [[ -s data/samples/access.log ]]; then
    cp data/samples/access.log data/logs/access.log
    chmod 0666 data/logs/access.log 2>/dev/null || true
    log "已导入真实样例到 data/logs/access.log（演示流量，后续 nginx 会追加）"
  else
    warn "data/samples/access.log 不存在，跳过样例导入"
  fi
fi

if [[ $INSTALL_CRON -eq 1 ]]; then
  have crontab || die "缺少 crontab"
  if crontab -l 2>/dev/null | grep -q '# logops-managed'; then
    log "cron 已安装，跳过"
  else
    log_path=$LOG_FILE
    [[ "$log_path" == /* ]] || log_path="$ROOT/$log_path"
    cron_tmp=$(mktemp)
    sed -e "s|@ROOT@|$ROOT|g" \
        -e "s|@LOG_PATH@|$log_path|g" \
        -e "s|@TOP_N@|$TOP_N|g" \
        "$ROOT/conf/logops.cron" > "$cron_tmp"
    { crontab -l 2>/dev/null || true; cat "$cron_tmp"; } | crontab -
    rm -f "$cron_tmp"
    log "cron 已安装（每 5 分钟巡检，每天 07:10 出报告）"
  fi
fi

log "初始化完成"
log "下一步: ./deploy.sh --demo"
