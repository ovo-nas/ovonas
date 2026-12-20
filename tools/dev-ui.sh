#!/usr/bin/env bash
# 本地体验 Web UI：构建并启动 helper(dev-auth) + core，前台等待 Ctrl-C。
#
# 仅用于本机体验与联调：
#   - Helper 以当前用户运行（[helper].allow_non_root = true），不执行任何特权操作；
#   - 二次认证使用 dev-auth 静态凭据，绝不用于生产；
#   - 数据落在 mktemp 创建的随机 0700 临时目录（除非显式 OVONAS_DEV_DIR）。
#
# 用法：
#   tools/dev-ui.sh
#   OVONAS_BIND=127.0.0.1:9000 tools/dev-ui.sh
#   OVONAS_DEV_DIR=~/ovonas-dev tools/dev-ui.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AUTO_DEV_DIR=false
if [[ -n "${OVONAS_DEV_DIR:-}" ]]; then
  DEV_DIR="$OVONAS_DEV_DIR"
else
  DEV_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ovonas-dev.XXXXXX")"
  AUTO_DEV_DIR=true
fi
BIND="${OVONAS_BIND:-127.0.0.1:8443}"
ADMIN_USER="${OVONAS_ADMIN_USER:-admin}"
if [[ -n "${OVONAS_ADMIN_PASSWORD:-}" ]]; then
  ADMIN_PASSWORD="$OVONAS_ADMIN_PASSWORD"
else
  ADMIN_PASSWORD="$(od -An -tx1 -N12 /dev/urandom | tr -d ' \n')"
fi
CORE_UID="$(id -u)"
WEB_DIST="${OVONAS_WEB_DIST:-$ROOT/web/dist}"

say() { printf '\033[1;36m==>\033[0m %s\n' "$*"; }

mkdir -p "$DEV_DIR"

if [[ ! -f "$WEB_DIST/index.html" ]]; then
  say "未找到前端构建产物：$WEB_DIST/index.html"
  say "请先构建：cd web && npm install && npm run build（或用 OVONAS_WEB_DIST 指定目录）"
  exit 1
fi

cat >"$DEV_DIR/config.toml" <<CONF
[server]
bind = "$BIND"

[helper]
socket = "$DEV_DIR/helper.sock"
peer_uid = $CORE_UID
allow_non_root = true
core_uid = $CORE_UID
ticket_key_file = "$DEV_DIR/ticket.key"
ticket_ttl_secs = 120
identity_map = "$DEV_DIR/identity.map"

[database]
path = "$DEV_DIR/ovonas.db"
backup_dir = "$DEV_DIR/backups"

[logging]
filter = "info"
audit_log = "$DEV_DIR/audit.log"

[storage]
pool_root = "$DEV_DIR/pool"

[apps]
catalog_dir = "$DEV_DIR/catalog"
apps_dir = "$DEV_DIR/apps"

[runtime]
state_dir = "$DEV_DIR/runtime-state"
run_dir = "$DEV_DIR/runtime-run"
subuid_file = "$DEV_DIR/subuid"
subgid_file = "$DEV_DIR/subgid"

[web]
dist_dir = "$WEB_DIST"
CONF

say "构建二进制（core + helper[dev-auth]）"
cargo build -q -p ovonas-core
cargo build -q -p ovonas-helper --features dev-auth

say "启动 helper（当前用户，非特权）"
rm -f "$DEV_DIR/helper.sock"
OVONAS_DEV_USER="$ADMIN_USER" OVONAS_DEV_PASSWORD="$ADMIN_PASSWORD" \
  "$ROOT/target/debug/ovonas-helper" --config "$DEV_DIR/config.toml" \
  >"$DEV_DIR/helper.log" 2>&1 &
HELPER_PID=$!

cleanup() {
  kill "$CORE_PID" "$HELPER_PID" 2>/dev/null || true
  wait 2>/dev/null || true
  if [[ "$AUTO_DEV_DIR" == true && "${OVONAS_KEEP_DEV_DIR:-}" != "1" ]]; then
    rm -rf "$DEV_DIR"
    say "已停止并清理随机临时目录。"
  else
    say "已停止。日志：$DEV_DIR/core.log 、$DEV_DIR/helper.log"
  fi
}
trap cleanup EXIT INT TERM

for _ in $(seq 1 50); do
  [[ -S "$DEV_DIR/helper.sock" ]] && break
  sleep 0.1
done

say "启动 core"
OVONAS_BOOTSTRAP_ADMIN_USER="$ADMIN_USER" OVONAS_BOOTSTRAP_ADMIN_PASSWORD="$ADMIN_PASSWORD" \
  OVONAS_BOOTSTRAP_ADMIN_UID="$(id -u)" OVONAS_BOOTSTRAP_ADMIN_GID="$(id -g)" \
  "$ROOT/target/debug/ovonas-core" --config "$DEV_DIR/config.toml" \
  >"$DEV_DIR/core.log" 2>&1 &
CORE_PID=$!

for _ in $(seq 1 100); do
  if curl -fsS -o /dev/null --max-time 1 "http://${BIND}/api/v1/health"; then
    break
  fi
  sleep 0.1
done

if ! curl -fsS -o /dev/null --max-time 2 "http://${BIND}/api/v1/health"; then
  say "Core 未在预期时间内就绪，查看 $DEV_DIR/core.log"
  exit 1
fi

cat <<INFO

  ovoNAS 开发实例已启动（仅本机体验）

  地址：   http://${BIND}
  账号：   ${ADMIN_USER}
  密码：   ${ADMIN_PASSWORD}
  数据：   ${DEV_DIR}（随机临时目录；OVONAS_KEEP_DEV_DIR=1 可在退出后保留）
  日志：   ${DEV_DIR}/core.log 、 ${DEV_DIR}/helper.log

  Ctrl-C 停止。
INFO

wait "$CORE_PID"
