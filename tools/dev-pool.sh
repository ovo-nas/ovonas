#!/usr/bin/env bash
# 为本地开发实例创建一个假的 ext4 存储池记录，用来体验文件管理界面。
#
# 仅用于 `tools/dev-ui.sh` 的本机体验模式：Helper 以当前用户运行，
# `files.rs` 在非 root 下会把“存在的目录”当作池根，不做 mountinfo 校验。
# 生产环境不会走这条路径。
#
# 用法：
#   tools/dev-pool.sh
#   OVONAS_DEV_DIR=~/ovonas-dev tools/dev-pool.sh
set -euo pipefail

DEV_DIR="${OVONAS_DEV_DIR:-/tmp/ovonas-dev}"
DB="$DEV_DIR/ovonas.db"
POOL="$DEV_DIR/pool"
POOL_ID="00000000-0000-4000-8000-000000000001"

if [[ ! -f "$DB" ]]; then
  echo "找不到数据库：$DB" >&2
  echo "请先运行 tools/dev-ui.sh，让它完成首次迁移后再执行本脚本。" >&2
  exit 1
fi

mkdir -p "$POOL/docs" "$POOL/media"
printf 'ovoNAS dev pool\n' >"$POOL/README.txt"
printf 'hello\n' >"$POOL/docs/hello.txt"

NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
sqlite3 "$DB" <<SQL
INSERT INTO pools (id, name, fs_type, fs_uuid, mount_path, status, origin, created_at, updated_at)
VALUES ('$POOL_ID', 'devpool', 'ext4', 'dev-fs-uuid', '$POOL', 'online', 'imported', '$NOW', '$NOW')
ON CONFLICT (id) DO UPDATE SET mount_path = excluded.mount_path, status = 'online', updated_at = excluded.updated_at;

INSERT INTO pool_members (pool_id, stable_id, stable_id_kind, role, added_at)
VALUES ('$POOL_ID', '/dev/disk/by-id/ovonas-dev', 'by_id', 'data', '$NOW')
ON CONFLICT (pool_id, stable_id) DO NOTHING;
SQL

echo "已创建开发存储池：devpool"
echo "  挂载点：$POOL"
echo "  文件管理：http://127.0.0.1:8443/#/files/$POOL_ID/"
echo "如果账号还没有宿主机 UID/GID，请在“用户”页为 admin 设置 host_uid=$(id -u)、host_gid=$(id -g)。"
