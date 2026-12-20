#!/usr/bin/env bash
#
# ovoNAS 安装脚本（Debian 优先，幂等）
#
# 做这些事：
#   1. 检查架构与发行版；
#   2. 创建无登录 shell 的系统用户 nas；
#   3. 按 §15 创建目录骨架；
#   4. 安装 systemd units、tmpfiles.d、PAM service；
#   5. 安装二进制与前端静态资源（源码树里存在才复制）；
#   6. 生成 /etc/ovonas/config.toml 并填写 helper.core_uid；
#   7. daemon-reload，enable socket 与 core。
#
# 不做这些事：
#   - 不安装任何依赖包（apt/dnf/pacman 一律不调用）；
#   - 不自动安装 Podman/uidmap；
#   - 不生成证书、不初始化数据库（由 Core 首次启动与初始化向导负责）。
#
# 用法：
#   sudo ./deploy/install.sh [--dry-run]
#
#   --dry-run  只打印将要执行的操作，不修改系统

set -euo pipefail

# ---------------------------------------------------------------------------
# 常量
# ---------------------------------------------------------------------------
readonly SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"

readonly NAS_USER="nas"
readonly NAS_GROUP="nas"
readonly CONFIG_DIR="/etc/ovonas"
readonly CONFIG_FILE="${CONFIG_DIR}/config.toml"
readonly LIB_DIR="/usr/lib/ovonas"
readonly SYSTEMD_DIR="/etc/systemd/system"
readonly TMPFILES_DIR="/usr/lib/tmpfiles.d"
readonly PAM_DIR="/etc/pam.d"

DRY_RUN=false

# ---------------------------------------------------------------------------
# 输出
# ---------------------------------------------------------------------------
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

# 统一执行入口：dry-run 时只打印，带引号的可复制命令。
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
  sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

# ---------------------------------------------------------------------------
# 参数
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      die "未知参数：$1（用 --help 查看用法）"
      ;;
  esac
  shift
done

# ---------------------------------------------------------------------------
# 预检
# ---------------------------------------------------------------------------
preflight() {
  if [[ "$DRY_RUN" == true ]]; then
    log "dry-run 模式：不会修改任何文件或服务"
  elif [[ "${EUID}" -ne 0 ]]; then
    die "需要 root 权限，请使用 sudo ./deploy/install.sh"
  fi

  [[ -f "${SCRIPT_DIR}/config.example.toml" ]] ||
    die "缺少 ${SCRIPT_DIR}/config.example.toml"
  for unit in ovonas-helper.socket ovonas-helper.service ovonas-core.service; do
    [[ -f "${SCRIPT_DIR}/systemd/${unit}" ]] || die "缺少 systemd 单元：${unit}"
  done
  [[ -f "${SCRIPT_DIR}/tmpfiles.d/ovonas.conf" ]] || die "缺少 tmpfiles 配置"
  [[ -f "${SCRIPT_DIR}/pam.d/ovonas" ]] || die "缺少 PAM service 模板"

  command -v install >/dev/null 2>&1 || die "缺少 install（coreutils）"
  command -v useradd >/dev/null 2>&1 || die "缺少 useradd（shadow-utils / passwd）"
  command -v sed >/dev/null 2>&1 || die "缺少 sed"

  check_arch
  check_os
}

check_arch() {
  local arch
  arch="$(uname -m)"
  case "$arch" in
    x86_64 | aarch64)
      log "架构：${arch}"
      ;;
    *)
      die "不支持的架构：${arch}（仅支持 x86_64 与 aarch64）"
      ;;
  esac
}

check_os() {
  [[ -r /etc/os-release ]] || die "无法读取 /etc/os-release，无法判断发行版"

  local os_id os_like pretty
  os_id="$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"' | head -n1)"
  os_like="$(sed -n 's/^ID_LIKE=//p' /etc/os-release | tr -d '"' | head -n1)"
  pretty="$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release | tr -d '"' | head -n1)"

  log "发行版：${pretty:-$os_id}"

  # Debian 优先；其他发行版只提示，不阻止安装（能力探测在运行期做）。
  local combined=" ${os_id} ${os_like} "
  case "$combined" in
    *debian* | *ubuntu*) ;;
    *)
      warn "当前脚本只在 Debian/Ubuntu 上验证过；${pretty:-$os_id} 可能需要手工调整"
      warn "PAM 模板默认使用 Debian 的 @include 写法，请检查 ${PAM_DIR}/ovonas"
      ;;
  esac
}

# ---------------------------------------------------------------------------
# 用户与目录
# ---------------------------------------------------------------------------
ensure_user() {
  if getent group "${NAS_GROUP}" >/dev/null 2>&1; then
    log "用户组 ${NAS_GROUP} 已存在"
  else
    log "创建系统用户组 ${NAS_GROUP}"
    run groupadd --system "${NAS_GROUP}"
  fi

  if id -u "${NAS_USER}" >/dev/null 2>&1; then
    log "系统用户 ${NAS_USER} 已存在"
    local shell
    shell="$(getent passwd "${NAS_USER}" | cut -d: -f7)"
    case "$shell" in
      */nologin | */false) ;;
      *) warn "用户 ${NAS_USER} 的 shell 是 ${shell}，建议改为 nologin" ;;
    esac
  else
    local nologin
    nologin="$(command -v nologin || true)"
    [[ -n "$nologin" ]] || nologin="/bin/false"
    log "创建系统用户 ${NAS_USER}（shell=${nologin}，无家目录）"
    run useradd \
      --system \
      --gid "${NAS_GROUP}" \
      --home-dir /var/lib/ovonas \
      --no-create-home \
      --shell "${nologin}" \
      --comment "ovoNAS service user" \
      "${NAS_USER}"
  fi
}

# 目录模式遵循 tmpfiles.d/ovonas.conf：一般 0750，数据库/备份/日志 0700。
ensure_directories() {
  log "创建目录骨架（按最小权限设置属主）"
  local entry path mode owner group
  while IFS='|' read -r path mode owner group; do
    [[ -n "$path" ]] || continue
    run install -d -o "$owner" -g "$group" -m "$mode" "$path"
  done <<'EOF'
/etc/ovonas|0750|root|nas
/etc/ovonas/certificates|0750|root|nas
/etc/ovonas/catalogs|0750|root|nas
/var/lib/ovonas|0750|root|nas
/var/lib/ovonas/database|0700|nas|nas
/var/lib/ovonas/apps|0750|root|nas
/var/lib/ovonas/catalog|0750|root|nas
/var/lib/ovonas-runtime|0755|root|root
/var/lib/ovonas/backups|0700|nas|nas
/var/lib/ovonas/tasks|0750|nas|nas
/var/log/ovonas|0750|root|nas
/run/ovonas|0750|root|nas
/run/ovonas-runtime|0755|root|root
/srv/ovonas-data|0755|root|nas
EOF

  # 审计日志由 Core（nas）与 Helper（root）双写；目录只允许 root/nas 进入，
  # 文件用 0660 让两者都能追加，不能靠“谁先创建”决定权限。
  local audit_log="/var/log/ovonas/audit.log"
  if [[ -e "$audit_log" ]]; then
    run chown root:"${NAS_GROUP}" "$audit_log"
    run chmod 0620 "$audit_log"
  else
    run install -m 0620 -o root -g "${NAS_GROUP}" /dev/null "$audit_log"
  fi

  # 程序目录必须属于 root：Helper 从这里以 root 运行，不能让 nas 替换二进制。
  run install -d -o root -g root -m 0755 "${LIB_DIR}"
}

# ---------------------------------------------------------------------------
# 文件安装
# ---------------------------------------------------------------------------
install_units() {
  log "安装 systemd units 到 ${SYSTEMD_DIR}"
  local unit
  for unit in ovonas-helper.socket ovonas-helper.service ovonas-core.service; do
    run install -m 0644 -o root -g root \
      "${SCRIPT_DIR}/systemd/${unit}" "${SYSTEMD_DIR}/${unit}"
  done
}

install_tmpfiles() {
  log "安装 tmpfiles.d 到 ${TMPFILES_DIR}/ovonas.conf"
  run install -m 0644 -o root -g root \
    "${SCRIPT_DIR}/tmpfiles.d/ovonas.conf" "${TMPFILES_DIR}/ovonas.conf"
}

install_docs() {
  log "安装部署说明到 ${LIB_DIR}/README.md"
  run install -m 0644 -o root -g root "${SCRIPT_DIR}/README.md" "${LIB_DIR}/README.md"
}

install_pam() {
  if [[ ! -d "${PAM_DIR}" ]]; then
    warn "未找到 ${PAM_DIR}：系统可能没有 PAM，Helper 的二次认证会 fail-closed"
    return 0
  fi

  log "安装 PAM service 到 ${PAM_DIR}/ovonas"
  if [[ -f "${PAM_DIR}/ovonas" ]] &&
    ! cmp -s "${SCRIPT_DIR}/pam.d/ovonas" "${PAM_DIR}/ovonas"; then
    local backup
    backup="${PAM_DIR}/ovonas.bak.$(date +%Y%m%d%H%M%S)"
    warn "已存在不同的 ${PAM_DIR}/ovonas，备份到 ${backup}"
    run cp -a "${PAM_DIR}/ovonas" "$backup"
  fi
  run install -m 0644 -o root -g root "${SCRIPT_DIR}/pam.d/ovonas" "${PAM_DIR}/ovonas"
}

install_samba_include() {
  local smb_conf="/etc/samba/smb.conf"
  local include_line="include = /etc/samba/ovonas.d/ovonas-shares.conf"

  if [[ ! -f "$smb_conf" ]]; then
    warn "未找到 ${smb_conf}：SMB 共享需要先安装 Samba；已跳过 include 配置"
    return 0
  fi
  if grep -Eq '^[[:space:]]*include[[:space:]]*=[[:space:]]*/etc/samba/ovonas\.d/ovonas-shares\.conf([[:space:]]*(#.*)?)?$' "$smb_conf"; then
    log "Samba 已包含 ovoNAS 共享片段"
    return 0
  fi

  local backup="${smb_conf}.ovonas.bak.$(date +%Y%m%d%H%M%S)"
  warn "将在 ${smb_conf} 末尾加入 ovoNAS include；原文件备份到 ${backup}"
  if [[ "$DRY_RUN" == true ]]; then
    log "[dry-run] 将备份 ${smb_conf} 并追加 include 行"
    return 0
  fi
  run cp -a "$smb_conf" "$backup"
  run install -d -m 0755 -o root -g root /etc/samba/ovonas.d
  {
    echo ""
    echo "# ovoNAS managed shares"
    echo "$include_line"
  } >>"$smb_conf"
  log "已加入 Samba include；重启 smbd 后生效（Helper 变更共享时会自动 reload）"
}

install_binaries() {
  local bin_dir="${OVONAS_BIN_DIR:-${REPO_ROOT}/target/release}"
  local missing=0

  log "安装二进制（来源 ${bin_dir}）"
  install_binary() {
    local src="$1" dst="$2"
    if [[ -f "$src" ]]; then
      run install -D -m 0755 -o root -g root "$src" "$dst"
    else
      warn "未找到 ${src}，跳过 ${dst}（先执行 cargo build --release）"
      missing=$((missing + 1))
    fi
  }

  install_binary "${bin_dir}/ovonas-core" "${LIB_DIR}/core"
  install_binary "${bin_dir}/ovonas-helper" "${LIB_DIR}/root-helper"
  install_binary "${bin_dir}/ovocli" "/usr/bin/ovocli"

  if [[ "$missing" -ge 2 ]]; then
    warn "核心二进制缺失，服务在补齐 ${LIB_DIR}/core 与 ${LIB_DIR}/root-helper 前无法启动"
  fi
}

install_web() {
  local dist="${REPO_ROOT}/web/dist"
  if [[ ! -d "$dist" ]] || [[ -z "$(ls -A "$dist" 2>/dev/null || true)" ]]; then
    warn "未找到 ${dist}：跳过 Web UI（cd web && npm install && npm run build 后重跑本脚本）"
    return 0
  fi

  if find "$dist" -type l -print -quit | grep -q .; then
    die "Web 构建产物包含符号链接，拒绝安装：${dist}"
  fi
  log "安装 Web UI 到 ${LIB_DIR}/web（先清理旧文件）"
  run rm -rf "${LIB_DIR}/web"
  run install -d -m 0755 -o root -g root "${LIB_DIR}/web"
  run cp -a "${dist}/." "${LIB_DIR}/web/"
  run chown -R root:root "${LIB_DIR}/web"
  run chmod -R a+rX "${LIB_DIR}/web"
}

# ---------------------------------------------------------------------------
# 配置
# ---------------------------------------------------------------------------
determine_core_uid() {
  local uid
  if uid="$(id -u "${NAS_USER}" 2>/dev/null)"; then
    printf '%s' "$uid"
  else
    # dry-run 下用户可能尚未创建；0 会让 Helper fail-closed，不会被误用。
    printf '0'
  fi
}

install_config() {
  local core_uid
  core_uid="$(determine_core_uid)"

  if [[ -f "$CONFIG_FILE" ]]; then
    log "保留现有配置 ${CONFIG_FILE}（不覆盖）"
    if ! grep -Eq "^core_uid = ${core_uid}([[:space:]]|$)" "$CONFIG_FILE"; then
      warn "现有配置的 helper.core_uid 不是 ${core_uid}（nas 的 uid），请手工核对"
    fi
    return 0
  fi

  log "生成 ${CONFIG_FILE}（helper.core_uid=${core_uid}）"
  run install -m 0640 -o root -g "${NAS_GROUP}" \
    "${SCRIPT_DIR}/config.example.toml" "$CONFIG_FILE"

  if [[ "$DRY_RUN" == true ]]; then
    printf '[dry-run] sed -i %q %q\n' \
      "s/^core_uid = 0.*/core_uid = ${core_uid}/" "$CONFIG_FILE"
  else
    sed -i "s/^core_uid = 0.*/core_uid = ${core_uid}  # 由 install.sh 自动填写/" "$CONFIG_FILE"
  fi
}

# ---------------------------------------------------------------------------
# 服务
# ---------------------------------------------------------------------------
apply_systemd() {
  if ! command -v systemctl >/dev/null 2>&1; then
    warn "未找到 systemctl：跳过服务注册，请手工启动 Core 与 Helper"
    return 0
  fi

  run systemd-tmpfiles --create "${TMPFILES_DIR}/ovonas.conf" ||
    warn "systemd-tmpfiles --create 失败，请检查 ${TMPFILES_DIR}/ovonas.conf"
  local audit_log="/var/log/ovonas/audit.log"
  if [[ -f "$audit_log" ]]; then
    run chown root:"${NAS_GROUP}" "$audit_log" || true
    run chmod 0620 "$audit_log" || true
    if command -v chattr >/dev/null 2>&1; then
      if [[ "$DRY_RUN" == true ]]; then
        log "[dry-run] chattr +a ${audit_log}"
      else
        chattr +a "$audit_log" 2>/dev/null ||
          warn "无法为 ${audit_log} 设置 append-only（文件系统可能不支持 chattr）"
      fi
    else
      warn "未找到 chattr：无法设置审计日志 append-only 标志"
    fi
  fi

  log "systemctl daemon-reload"
  run systemctl daemon-reload || warn "systemctl daemon-reload 失败（容器内没有 systemd？）"

  log "启用并启动 Helper socket activation"
  run systemctl enable ovonas-helper.socket ||
    warn "enable ovonas-helper.socket 失败"
  run systemctl start ovonas-helper.socket ||
    warn "启动 ovonas-helper.socket 失败，见 systemctl status ovonas-helper.socket"

  log "启用 Core 并重启以加载新配置"
  run systemctl enable ovonas-core.service ||
    warn "enable ovonas-core.service 失败"
  run systemctl restart ovonas-core.service ||
    warn "启动 ovonas-core.service 失败，见 journalctl -u ovonas-core"
}

print_next_steps() {
  local core_uid headline written
  core_uid="$(determine_core_uid)"

  if [[ "$DRY_RUN" == true ]]; then
    headline="dry-run 完成（未做任何修改）。"
    written="将写入："
  else
    headline="安装完成。"
    written="已写入："
  fi

  cat <<EOF

${C_INFO}${headline}${C_OFF}

${written}
  /etc/ovonas/config.toml        (root:${NAS_GROUP} 0640, helper.core_uid=${core_uid})
  ${SYSTEMD_DIR}/ovonas-helper.socket
  ${SYSTEMD_DIR}/ovonas-helper.service
  ${SYSTEMD_DIR}/ovonas-core.service
  ${TMPFILES_DIR}/ovonas.conf
  ${PAM_DIR}/ovonas

后续步骤：
  1. 检查配置：/etc/ovonas/config.toml
     - 对外访问时把 server.bind 改为 0.0.0.0:443（P0 未启用 TLS 时保持 8443）；
     - 确认 helper.core_uid = ${core_uid}（nas 的 uid，0 表示未初始化）；
     - 严格模式需另建 drop-in，见 deploy/README.md。
  2. 状态与日志：
       systemctl status ovonas-helper.socket ovonas-core.service
       journalctl -u ovonas-core -f
       journalctl -u ovonas-helper -f
  3. 前端：若 web/dist 尚未构建，执行
       cd web && npm install && npm run build && sudo ./deploy/install.sh
  4. 浏览器访问 https://<主机名>:8443（TLS/本地 CA 在 P5 实现；
     当前可用 curl -k 或开发模式 npm run dev 验证）。

注意：本脚本不安装任何依赖包，也不安装 Podman/uidmap。容器管理需要宿主机另行安装
podman、uidmap、crun 与 podman-compose；Helper 会以映射的 Linux 用户身份运行 rootless Podman。
EOF
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
main() {
  preflight
  ensure_user
  ensure_directories
  install_units
  install_tmpfiles
  install_docs
  install_pam
  install_samba_include
  install_binaries
  install_web
  install_config
  apply_systemd
  print_next_steps
}

main "$@"
