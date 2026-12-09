#!/usr/bin/env bash
# 把子模块 URL 指向 GitHub SSH 地址。
#
# 适用于：HTTPS 访问 GitHub 不稳定、但 SSH（含 ssh.github.com:443）可用的网络环境。
# 与 tools/link-local-remotes.sh 二选一：
#   - link-local-remotes.sh：完全离线，指向本地裸仓库；
#   - link-ssh-remotes.sh  ：联网但 HTTPS 被干扰，指向 git@github.com。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ORG="${OVONAS_ORG:-ovo-nas}"

cd "$ROOT"

paths=(
  crates/ovonas-common
  crates/ovonas-rpc
  crates/ovonas-pam
  crates/ovonas-core
  crates/ovonas-helper
  crates/ovonas-cli
  crates/ovonas-storage
  web
)
names=(
  ovonas-common
  ovonas-rpc
  ovonas-pam
  ovonas-core
  ovonas-helper
  ovonas-cli
  ovonas-storage
  ovonas-web
)

for i in "${!paths[@]}"; do
  git config "submodule.${paths[$i]}.url" "git@github.com:$ORG/${names[$i]}.git"
  echo "  ${paths[$i]} -> git@github.com:$ORG/${names[$i]}.git"
done

echo "完成。git submodule sync 会改回 .gitmodules 中的 HTTPS 地址。"
