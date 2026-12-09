#!/usr/bin/env bash
# 把超项目与各子仓库推送到 GitHub 组织（默认 ovo-nas）。
#
# 前置：已 `gh auth login`，或在各仓库配置好可用的 github remote。
# 用法：
#   tools/publish-repos.sh            # 推送到 https://github.com/ovo-nas
#   ORG=my-org tools/publish-repos.sh # 推送到其他组织/用户
set -euo pipefail

ORG="${ORG:-ovo-nas}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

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

push_repo() {
  local dir="$1" name="$2"
  pushd "$dir" >/dev/null

  if ! git remote get-url github >/dev/null 2>&1; then
    if command -v gh >/dev/null 2>&1; then
      echo "== 创建 $ORG/$name =="
      gh repo create "$ORG/$name" --private --source . --remote github --push || {
        echo "!! 创建失败，请手动创建后重试：$ORG/$name" >&2
        popd >/dev/null
        return 1
      }
    else
      git remote add github "git@github.com:$ORG/$name.git"
    fi
  fi

  git push -u github main --tags
  popd >/dev/null
}

for path in "${paths[@]}"; do
  push_repo "$ROOT/$path" "$(basename "$path")"
done

echo "== 超项目 =="
cd "$ROOT"
git remote get-url github >/dev/null 2>&1 || git remote add github "git@github.com:$ORG/ovonas.git"
git push -u github main

echo "完成。子模块的 .gitmodules 已指向 https://github.com/$ORG/<repo>.git"
