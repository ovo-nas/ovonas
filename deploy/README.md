# ovoNAS 部署文件（Debian 12 验证）

systemd units、tmpfiles.d、PAM service、配置示例与安装/卸载脚本。**Debian 优先**；其他发行版仅做能力探测与提示，不自动适配。

```text
deploy/
├── install.sh                 # 幂等安装（支持 --dry-run）
├── uninstall.sh               # 卸载（默认保留用户数据）
├── config.example.toml        # /etc/ovonas/config.toml 模板
├── systemd/
│   ├── ovonas-helper.socket   # socket activation，nas:nas 0600
│   ├── ovonas-helper.service  # root，共享宿主机 mount namespace
│   └── ovonas-core.service    # nas，最小权限
├── tmpfiles.d/ovonas.conf     # 目录骨架与 audit.log 权限
└── pam.d/ovonas               # 专用二次认证 PAM service
```

## 前置条件与构建

运行时要求：Linux + systemd + PAM + 可选 `tar`。Core 需要可写 `/var/lib/ovonas/database`；Helper 以 root 运行并需要 `mount`/`mkfs`/`btrfs`/`wipefs`/`smbcontrol` 等白名单工具（按启用功能安装）。

容器管理额外需要宿主机安装（install.sh 不自动安装）：

```bash
# Debian 12 示例
sudo apt-get install -y podman uidmap crun
# 可选：应用商店 Compose 支持（当前商店部署接口尚未开放，仅运行时探测）
sudo apt-get install -y podman-compose
# util-linux 的 setpriv 用于 Helper 切换映射用户（Debian 默认已装）
command -v setpriv
```

**install.sh 不安装任何依赖包，也不安装 Podman、Samba、NFS 服务。** 构建需要：

```bash
sudo apt-get install -y build-essential pkg-config libpam0g-dev clang libclang-dev
# 前端另需 Node.js >= 20.19
cd web && npm ci && npm run build && cd ..
cargo build --release -p ovonas-core -p ovonas-helper -p ovonas-cli
```

## 安装

```bash
sudo ./deploy/install.sh --dry-run
sudo ./deploy/install.sh
```

安装步骤：

1. 检查架构与 `/etc/os-release`（Debian/Ubuntu 之外只警告）。
2. 创建系统用户/组 `nas`（`--system --no-create-home --shell nologin`）。
3. 创建目录骨架（含 `/var/lib/ovonas-runtime`、`/run/ovonas-runtime` root:root 0755）与 `/var/log/ovonas/audit.log`（root:nas `0620`，并尝试 `chattr +a` 只追加）。
4. 安装 3 个 unit 到 `/etc/systemd/system/`、tmpfiles 到 `/usr/lib/tmpfiles.d/ovonas.conf`、PAM 到 `/etc/pam.d/ovonas`。
5. 从 `target/release/`（可用 `OVONAS_BIN_DIR` 覆盖）安装：
   - `ovonas-core` → `/usr/lib/ovonas/core`
   - `ovonas-helper` → `/usr/lib/ovonas/root-helper`
   - `ovocli` → `/usr/bin/ovocli`
   - `web/dist/` → `/usr/lib/ovonas/web/`
6. 若 `/etc/ovonas/config.toml` 不存在则生成（root:nas `0640`）并填入 `helper.core_uid = id -u nas`；已存在配置**不覆盖**。
7. 若 `/etc/samba/smb.conf` 存在且尚未包含 `include = /etc/samba/ovonas.d/ovonas-shares.conf`，备份后追加。
8. `systemd-tmpfiles --create`、`daemon-reload`、启用 socket、启用并重启 Core。

首次打开 Web UI 会进入安装引导创建管理员；无需手工执行 `useradd` 或 `ovocli` 初始化。

## 目录与权限

| 路径 | 属主:组 | 模式 | 用途 |
|---|---|---|---|
| `/etc/ovonas`、`catalogs`、`certificates` | root:nas | 0750 | 配置、Catalog、证书（Core 只读） |
| `/etc/ovonas/config.toml` | root:nas | 0640 | 部署配置 |
| `/var/lib/ovonas` | root:nas | 0750 | 管理状态根 |
| `/var/lib/ovonas/database` | nas:nas | 0700 | SQLite + WAL（首次启动创建/迁移） |
| `/var/lib/ovonas/backups` | nas:nas | 0700 | 升级前 DB 备份 |
| `/var/lib/ovonas/tasks` | nas:nas | 0750 | 任务辅助目录 |
| `/var/lib/ovonas/apps`、`catalog` | root:nas | 0750 | 应用目录（当前只读/未启用部署） |
| `/var/lib/ovonas-runtime` | root:root | 0755 | 用户态 Podman 状态根；每 UID 子目录 0700 归映射用户 |
| `/run/ovonas-runtime` | root:root | 0755 | 用户态 Podman `XDG_RUNTIME_DIR` 根；每 UID 子目录 0700 |
| `/var/log/ovonas` | root:nas | 0750 | 日志目录（Core 不能替换） |
| `/var/log/ovonas/audit.log` | root:nas | 0620 + `chattr +a` | Core/Helper 追加写审计（JSONL，只追加；Core 清空只删 SQLite 可查询表） |
| `/run/ovonas` | root:nas | 0750 | Helper socket 目录 |
| `/run/ovonas/helper.sock` | nas:nas | 0600 | systemd socket activation |
| `/srv/ovonas-data` | root:nas | 0755 | 默认存储池根目录 |
| `/usr/lib/ovonas` | root:root | 0755 | Core / Helper 二进制与 Web 静态资源 |

升级前存在待执行数据库迁移时，Core 会先 `VACUUM INTO` 备份到 `/var/lib/ovonas/backups/`。

## systemd 单元要点

### Helper（root，共享宿主机 mount namespace）

```ini
User=root; Group=root
# 用户态 Podman 需要 setuid 的 newuidmap/newgidmap 写入 uid_map/gid_map，
# 因此这里不能设 NoNewPrivileges=yes（Helper 本身已是 root）
NoNewPrivileges=no
PrivateTmp=no
ProtectSystem=no; ProtectHome=no
PrivateDevices=no; PrivateMounts=no
ProtectKernelTunables=no; ProtectControlGroups=no
ProtectKernelModules=no; ProtectKernelLogs=no
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK
MemoryDenyWriteExecute=no
# seccomp/sethostname/setdomainname 是 crun 在 user/UTS namespace 中运行所需
SystemCallFilter=@system-service @mount seccomp sethostname setdomainname
SystemCallArchitectures=native
SystemCallErrorNumber=EPERM
```

> 若未放行上述调用，rootless 容器启动会分别报 `newuidmap: write to uid_map failed: Operation not permitted`、`crun: sethostname: Operation not permitted` 或 `crun: seccomp: Operation not permitted`。

**关键约束**：Helper 执行的 `mount` 必须对宿主机、Core、SMB/NFS 可见。因此**禁止**给 Helper 设置 `PrivateTmp=yes`、`PrivateMounts=yes`、`ProtectSystem=strict`、`ReadWritePaths=` 等会创建私有 mount namespace 的选项。`RestrictAddressFamilies` 必须包含 `AF_NETLINK`，否则 `smbcontrol` 等工具无法枚举接口。

### Core（nas，非特权）

```ini
User=nas; Group=nas
AmbientCapabilities=
CapabilityBoundingSet=
NoNewPrivileges=yes
PrivateTmp=yes; PrivateDevices=yes
ProtectSystem=strict; ProtectHome=yes
ReadWritePaths=/var/lib/ovonas /var/log/ovonas /run/ovonas
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
MemoryDenyWriteExecute=yes
SystemCallFilter=@system-service
```

Core 不持有任何 capability。若要把 `server.bind` 改为 `<1024` 端口，需要单独配置 `CAP_NET_BIND_SERVICE`；否则使用高位端口或反向代理。

### socket activation

`ovonas-helper.socket` 使用 systemd socket activation（`LISTEN_FDS`），socket 属主 `nas:nas`、模式 `0600`。`ovonas-rpc` 读取继承 fd；未检测到 `LISTEN_FDS` 时 Helper 回退自行绑定 socket（仅开发/调试）。

## 配置要点

完整字段见 [`config.example.toml`](config.example.toml) 与 `crates/ovonas-common/src/config.rs`。

- `[server].bind`：默认 `127.0.0.1:8443`；Core 内置 HTTPS 管理面（`[server.tls]`）。任何非回环监听必须启用 TLS，否则配置校验拒绝启动；反向代理场景可绑定回环并由本地 HTTPS 代理转发。
- `[server.trusted_proxies]`：只有列出的反向代理地址才会采信 `X-Forwarded-*`。
- `[helper].core_uid`：必须等于 `id -u nas`；`0` 为 fail-closed。
- `[helper].ticket_key_file`：`/var/lib/ovonas/helper-ticket.key`（Helper 首次启动生成 0600）。
- `[storage].strict_pool_root` 与 `pool_root`：严格模式（由 Helper `policy::ensure_mount` 强制挂载点必须在 `pool_root` 内）。**不要**用 `ProtectSystem=strict` / `ReadWritePaths` 给 Helper 做挂载沙箱，原因同上。
- `[shares]`：
  - `webdav_enabled` / `ftp_enabled`：Core 进程内服务监听地址；文件 I/O 仍经 Helper。
  - `[server.tls] enabled=true` + `certificate` / `private_key`：为 Core 管理面 HTTPS 与内置 WebDAV / FTP 启用 TLS/FTPS（缺失/不匹配时拒绝启动；非回环 WebDAV/FTP 明文监听会被配置校验拒绝）。自签示例：`openssl req -x509 -newkey rsa:2048 -nodes -keyout server.key -out server.crt -subj "/CN=ovonas.local" -addext "subjectAltName=DNS:ovonas.local,DNS:localhost,IP:127.0.0.1"`，证书/私钥安装为 `0640 root:nas`。
  - `smb_enabled`：Helper 生成 `/etc/samba/ovonas.d/ovonas-shares.conf`，执行 `smbcontrol smbd reload-config`；SMB 密码通过 `smbpasswd` 同步。
  - `nfs_enabled`：写入 `/etc/exports.d/ovonas.exports`，执行 `exportfs -ra`。

修改配置后：Core 侧配置（如 storage/shares 监听）重启 `ovonas-core`；Helper 侧参数（socket/ticket key/core_uid 等）需要同时重启 `ovonas-helper`。

## 认证与部署安全

- 首次管理员：通过 Web 安装引导创建，自动建立会话并写审计；重复调用被 409 拒绝。
- 登录：Argon2id + 会话 Cookie（HttpOnly/Secure/SameSite=Lax）+ CSRF；默认 8h 绝对、30min 空闲。
- 二次认证：`POST /api/v1/auth/reauth` 只提交密码（当前登录用户）；Helper 用 `/etc/pam.d/ovonas` 校验映射的 Linux 账号密码，签发绑定操作/目标/摘要的 HMAC 票据，TTL 约 120 秒。
- 密码：Web/API 登录、WebDAV、FTP 与二次认证统一使用映射 Linux 账号的 PAM 密码；Core 不保存密码哈希（`chpasswd` 经 Helper 修改）。
- 依赖：Core 与 Helper 均可写审计文件（0660 root:nas）；Core 不能替换日志目录、配置、socket 或票据密钥。
- `dev-auth` / `allow_non_root=true` 仅用于本地开发与测试，**禁止生产使用**。

## 文件共享服务

- **SMB**：宿主机安装 Samba；共享增删改后 Helper 生成 include 并 reload；用户密码由 Helper 调用 `smbpasswd -a -s`（stdin）从 ovoNAS 密码同步。
- **NFS**：宿主机安装 `nfs-kernel-server`；每个共享的 `nfs_clients` 为空格分隔的允许客户端，默认别留 `*`。NFS 使用 `sec=sys`，客户端 UID 映射，`allowed_users/groups` 只作用于 SMB/WebDAV/FTP。
- **WebDAV/FTP**：Core 进程内服务，认证经 Helper PAM（统一映射 Linux 密码）并限流、审计；删除进入回收站；WebDAV PROPPATCH 死属性持久化；FTP 流式分块；配置证书后启用 HTTPS/FTPS（非回环明文监听会被配置校验拒绝）。

## 用户态 Podman 容器管理

- 每个 ovoNAS 用户映射到同名 Linux 账号；Helper 通过 `/usr/bin/setpriv --reuid <uid> --regid <gid> --init-groups` 切换到该用户后执行固定模板的 `podman` 命令，不经过 Docker，也不需要容器守护进程或 socket。
- 首次访问时 Helper 在该 UID 的 `/var/lib/ovonas-runtime/<uid>`（0700）下创建 `HOME`/`XDG_DATA_HOME`/`XDG_CONFIG_HOME`/`XDG_CACHE_HOME`，在 `/run/ovonas-runtime/<uid>`（0700）创建 `XDG_RUNTIME_DIR`；root 权限下自动向 `/etc/subuid`、`/etc/subgid` 追加缺失的 65536 从属 ID 区间（已有条目/其他区间不会覆盖，检测重叠，原子写入，拒绝符号链接）。
- 需先安装 `podman`、`uidmap`、`crun` 与 `podman-compose`（用于 Compose 项目管理）；`newuidmap`/`newgidmap` 必须保留 setuid root（`uidmap` 包默认），`setpriv` 来自 util-linux。
- 管理页 `#/containers/{overview,containers,compose,images,registry,networks}`（旧 `#/docker` 兼容）：概览（健康统计/CPU/内存/网络趋势、服务开关、开机自动启动）、容器（添加/日志/启停重启删除/统计）、Compose 项目、本地镜像（拉取/运行/删除）、镜像仓库搜索（Docker Hub）、网络管理、加速源与代理设置。变更操作需二次认证票据（`container.create/start/stop/restart/remove`、`image.pull/remove`、`compose.manage`、`network.manage`、`runtime.settings`），Helper 只允许固定 Podman/podman-compose 模板。
- 设置文件：`runtime.state_dir/prefs/<uid>.json`（root 0600，包含代理密码/加速源/服务开关/所选存储池）与用户态 `<home>/.config/ovonas/registries.conf`、`<home>/.config/containers/storage.conf`；API 不返回代理密码。停用服务会停止全部运行中容器并阻止创建/启动/拉取/Compose up；Core 启动后自动启动带 `ovonas.autostart=true` 标签的容器。
- 存储位置：概览「存储位置」可在系统默认与任一已挂载存储池间切换；自定义位置为 `<pool_mount>/.ovonas/runtime/<uid>/containers/storage`（`.ovonas` 为内部目录，文件管理/WebDAV/FTP 隐藏并拒绝访问；池根必要时补 x 执行位，目录属主为目标用户、0700），切换时停止容器并通过用户态 `cp -a` 迁移容器/镜像数据；目标非空拒绝覆盖。Helper 固定命令白名单新增 `cp -a -- <源> <目标>` 模板（仅以映射用户身份执行）。
- 不使用 rootful Podman 或 Docker Socket；容器不能继承 `nas` 的 Helper socket/数据库权限（rootless 进程映射为普通映射用户）。
- 删除 ovoNAS 用户前 Helper 会先 `podman rm --force` 清理该用户态容器并删除对应 UID 的状态目录，防止 UID 复用后新用户继承旧容器；随后删除 Linux 账号与私有主组（存储池文件保留）。
- 限制：管理页只显示/管理当前登录用户的 rootless 命名空间；不提供 exec、任意 Podman 参数、`--privileged` 或自动安装 Podman；应用商店 Compose 自动部署仍返回未开放。

## 运行与排障

```bash
systemctl status ovonas-helper.socket ovonas-helper.service ovonas-core.service
journalctl -u ovonas-core -f
journalctl -u ovonas-helper -f
systemd-analyze verify deploy/systemd/*.service
systemd-analyze security ovonas-helper.service   # 注意：Helper 有意保持宽松沙箱
```

常见问题：

- `helper unreachable`：确认 `ovonas-helper.socket` 属主 `nas`、模式 0600，`core_uid` 等于 `id -u nas` 且不为 0。
- 挂载后宿主机看不到：检查 Helper unit 是否被加入 `PrivateTmp=yes`/`PrivateMounts=yes`/`ProtectSystem=strict`/`ReadWritePaths=`。
- `smbcontrol` 报无法确定网络接口：确认 `RestrictAddressFamilies` 包含 `AF_NETLINK`。
- Btrfs 多盘池操作报 `storage.device_busy`：确认系统有 `/sys/fs/btrfs/<uuid>/devices/*` 且 Helper 已更新到包含多设备 UUID 映射修复的版本。
- 运行时提示 `newuidmap: write to uid_map failed: Operation not permitted`：检查 Helper unit 是否被 `NoNewPrivileges=yes` 覆盖（需为 `no`），并确认 `uidmap` 已装、`newuidmap` 仍是 setuid root。
- Podman 容器启动报 `sethostname` / `seccomp: Operation not permitted`：确认 Helper unit 的 `SystemCallFilter` 包含 `seccomp sethostname setdomainname`，修改后 `systemctl daemon-reload && systemctl restart ovonas-helper`。
- 状态显示用户不是预期账号：当前页面按登录用户映射的宿主机 Linux 账号运行 rootless Podman（例如初始管理员映射到 `debian` 时，其 UI 容器属于 `debian` 的用户态命名空间）；需要切换请使用对应的 ovoNAS 用户登录。
- 运行时自动安装/应用部署返回不支持：当前 Demo 不自动安装 Podman，应用商店 Compose 部署尚未开放，见根 README「已知边界」。

## 卸载

```bash
sudo ./deploy/uninstall.sh --dry-run
sudo ./deploy/uninstall.sh                 # 默认保留 /var/lib/ovonas、/var/log/ovonas、/srv/ovonas-data 与 nas 用户
# 用户态 Podman 状态与 /etc/subuid/subgid 条目需人工确认后清理（脚本不自动删除映射用户数据）
sudo ./deploy/uninstall.sh --purge --yes   # 连数据一起删除（危险）
```

默认卸载会把 `/etc/ovonas` 打包到 `/var/lib/ovonas/backups/etc-ovonas-<时间戳>.tar.gz` 后再删除，并打印手工清理数据目录与 `nas` 用户的命令。
