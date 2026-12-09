#!/usr/bin/env bash
# 把子模块 URL 指向本地裸仓库（离线开发 / 尚未推送到 GitHub 时使用）。
#
# 本地裸仓库的位置由 OVONAS_REMOTES 控制，默认 $HOME/.local/share/ovo-nas-remotes。
# 执行后 `git submodule update --init --recursive` 不依赖网络。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMOTES="${OVONAS_REMOTES:-$HOME/.local/share/ovo-nas-remotes}"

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
  path="${paths[$i]}"
  name="${names[$i]}"
  if [[ -d "$REMOTES/$name.git" ]]; then
    git config "submodule.$path.url" "$REMOTES/$name.git"
    echo "  $path -> $REMOTES/$name.git"
  else
    echo "  跳过 $path：$REMOTES/$name.git 不存在"
  fi
done

echo "完成。注意：git submodule sync 会把 URL 改回 .gitmodules 中的 GitHub 地址。"
