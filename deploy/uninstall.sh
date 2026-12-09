#!/usr/bin/env bash
#
# ovoNAS 卸载脚本
#
# 默认行为：
#   - 停止并禁用 systemd 服务（socket + core + helper）；
#   - 删除 units、tmpfiles、PAM service、二进制与 Web 静态资源；
#   - 把 /etc/ovonas 打包备份到 /var/lib/ovonas/backups/ 后删除；
#   - **保留 /var/lib/ovonas（数据库、任务、应用定义、备份）与 /srv/ovonas-data
#     （用户数据）**，并保留 nas 用户，避免用户数据失去属主。
#
# 用法：
#   sudo ./deploy/uninstall.sh [--dry-run]
#   sudo ./deploy/uninstall.sh --purge --yes   # 连同管理状态与用户数据一起删除
#
#   --dry-run  只打印将要执行的操作
#   --purge    额外删除 /var/lib/ovonas、/var/log/ovonas、/srv/ovonas-data
#   --yes      确认 --purge（不可恢复）

set -euo pipefail

readonly SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly NAS_USER="nas"
readonly NAS_GROUP="nas"
readonly CONFIG_DIR="/etc/ovonas"
readonly LIB_DIR="/usr/lib/ovonas"
readonly SYSTEMD_DIR="/etc/systemd/system"
readonly TMPFILES_FILE="/usr/lib/tmpfiles.d/ovonas.conf"
readonly PAM_FILE="/etc/pam.d/ovonas"
readonly STATE_DIR="/var/lib/ovonas"
readonly LOG_DIR="/var/log/ovonas"
readonly DATA_DIR="/srv/ovonas-data"

DRY_RUN=false
PURGE=false
ASSUME_YES=false

if [[ -t 1 ]]; then
  readonly C_INFO=$'\033[1;34m'
  readonly C_WARN=$'\033[1;33m'
  readonly C_ERR=$'\033[1;31m'
  readonly C_OFF=$'\033[0m'
else
  readonly C_INFO=""
  readonly C_WARN=""
  readonly C_ERR=""
  readonly C_OFF=""
fi

log() { printf '%s==>%s %s\n' "$C_INFO" "$C_OFF" "$*"; }
warn() { printf '%s警告:%s %s\n' "$C_WARN" "$C_OFF" "$*" >&2; }
die() {
  printf '%s错误:%s %s\n' "$C_ERR" "$C_OFF" "$*" >&2
  exit 1
}

run() {
  if [[ "$DRY_RUN" == true ]]; then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

usage() {
  sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true ;;
    --purge) PURGE=true ;;
    --yes | -y) ASSUME_YES=true ;;
    -h | --help)
      usage
      exit 0
      ;;
    *) die "未知参数：$1（用 --help 查看用法）" ;;
  esac
  shift
done

if [[ "$DRY_RUN" != true && "${EUID}" -ne 0 ]]; then
  die "需要 root 权限，请使用 sudo ./deploy/uninstall.sh"
fi

if [[ "$PURGE" == true && "$ASSUME_YES" != true ]]; then
  die "--purge 会永久删除用户数据，必须同时传 --yes"
fi

if [[ "$PURGE" == true ]]; then
  warn "purge 模式：将永久删除 ${STATE_DIR}、${LOG_DIR}、${DATA_DIR}"
  warn "此操作不可恢复。按 Ctrl-C 可在 5 秒内中止。"
  [[ "$DRY_RUN" == true ]] || sleep 5
fi

# ---------------------------------------------------------------------------
# 1. 停止服务
# ---------------------------------------------------------------------------
if command -v systemctl >/dev/null 2>&1; then
  log "停止并禁用服务"
  run systemctl disable --now ovonas-core.service || warn "停用 ovonas-core.service 失败"
  run systemctl disable --now ovonas-helper.socket || warn "停用 ovonas-helper.socket 失败"
  run systemctl stop ovonas-helper.service || warn "停止 ovonas-helper.service 失败"
else
  warn "未找到 systemctl，跳过服务停止"
fi

# ---------------------------------------------------------------------------
# 2. 删除 units 与配置文件
# ---------------------------------------------------------------------------
log "删除 systemd units"
run rm -f \
  "${SYSTEMD_DIR}/ovonas-core.service" \
  "${SYSTEMD_DIR}/ovonas-helper.service" \
  "${SYSTEMD_DIR}/ovonas-helper.socket"
run rm -rf \
  "${SYSTEMD_DIR}/ovonas-core.service.d" \
  "${SYSTEMD_DIR}/ovonas-helper.service.d"

log "删除 tmpfiles 与 PAM service"
run rm -f "${TMPFILES_FILE}"
run rm -f "${PAM_FILE}"

# ---------------------------------------------------------------------------
# 3. 备份并删除 /etc/ovonas
# ---------------------------------------------------------------------------
if [[ -d "$CONFIG_DIR" ]]; then
  local_backup="${STATE_DIR}/backups/etc-ovonas-$(date +%Y%m%d-%H%M%S).tar.gz"
  log "备份 ${CONFIG_DIR} → ${local_backup}"
  if [[ "$DRY_RUN" == true ]]; then
    run install -d -m 0700 "${STATE_DIR}/backups"
    printf '[dry-run] tar -czf %q -C /etc ovonas\n' "$local_backup"
    printf '[dry-run] rm -rf %q\n' "$CONFIG_DIR"
  elif command -v tar >/dev/null 2>&1; then
    install -d -m 0700 "${STATE_DIR}/backups"
    tar -czf "$local_backup" -C /etc ovonas
    rm -rf "$CONFIG_DIR"
  else
    local_backup="${STATE_DIR}/backups/etc-ovonas-$(date +%Y%m%d-%H%M%S)"
    install -d -m 0700 "${STATE_DIR}/backups"
    mv "$CONFIG_DIR" "$local_backup"
    warn "未找到 tar，已将配置移动到 ${local_backup}"
  fi
else
  log "${CONFIG_DIR} 不存在，跳过"
fi

# ---------------------------------------------------------------------------
# 4. 删除程序文件
# ---------------------------------------------------------------------------
log "删除二进制与 Web 静态资源"
run rm -rf "$LIB_DIR"
run rm -f /usr/bin/ovocli
run rm -f /run/ovonas/helper.sock

if command -v systemctl >/dev/null 2>&1; then
  run systemctl daemon-reload || warn "systemctl daemon-reload 失败"
  run systemctl reset-failed || true
fi

# ---------------------------------------------------------------------------
# 5. 数据目录
# ---------------------------------------------------------------------------
if [[ "$PURGE" == true ]]; then
  log "purge：删除管理状态、日志与用户数据"
  run rm -rf "$STATE_DIR"
  run rm -rf "$LOG_DIR"
  run rm -rf "$DATA_DIR"
else
  log "保留管理状态与用户数据"
  cat <<EOF

  保留（未删除）：
    ${STATE_DIR}    数据库、任务、应用定义、备份
    ${LOG_DIR}      日志与审计
    ${DATA_DIR}     存储池与用户数据
    用户/用户组     ${NAS_USER}:${NAS_GROUP}

  确认不再需要后，可手工清理：

    sudo rm -rf ${STATE_DIR}
    sudo rm -rf ${LOG_DIR}
    sudo rm -rf ${DATA_DIR}
    sudo userdel ${NAS_USER}
    sudo groupdel ${NAS_GROUP}

  警告：${DATA_DIR} 可能包含用户数据，删除前务必确认已备份。
EOF
fi

# ---------------------------------------------------------------------------
# 6. 尾声
# ---------------------------------------------------------------------------
if [[ "$PURGE" != true ]]; then
  log "卸载完成（数据已保留）"
else
  log "卸载完成（数据已删除）"
fi

cat <<EOF

如需重新安装：sudo ./deploy/install.sh

残留检查：
  systemctl list-unit-files 'ovonas-*'    # 应无输出
  ls -d ${LIB_DIR} ${CONFIG_DIR} 2>/dev/null  # 应无输出
EOF
