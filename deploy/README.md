# ovoNAS 部署文件

systemd units、tmpfiles.d、PAM service、配置示例与安装/卸载脚本。**Debian 优先**，
其他发行版只做能力探测与提示，不自动适配。

```text
deploy/
├── install.sh                 # 幂等安装（支持 --dry-run）
├── uninstall.sh               # 卸载（默认保留用户数据）
├── config.example.toml        # /etc/ovonas/config.toml 模板
├── systemd/
│   ├── ovonas-helper.socket   # socket activation，nas:nas 0600
│   ├── ovonas-helper.service  # root，默认宽松沙箱
│   └── ovonas-core.service    # nas，最小权限
├── tmpfiles.d/ovonas.conf     # 目录骨架（§15）
└── pam.d/ovonas               # 二次认证专用 PAM service
```

## 从源码构建（Debian 12 验证）

`install.sh` 不安装依赖包，但**构建**需要：

```bash
sudo apt-get install -y build-essential pkg-config libpam0g-dev libclang-dev
```

- `libpam0g-dev`：`ovonas-pam` 链接系统 PAM；
- `libclang-dev`：`pam-sys` 通过 bindgen 生成绑定，构建期需要 libclang；
- 前端另需 Node.js 22（`cd web && npm ci && npm run build`）。

在 Debian 12 容器中已用 Rust 1.99 完成 `cargo build --workspace --release`、
`cargo test --workspace`（214 个测试）与 `cargo test -p ovonas-pam -- --ignored`
（真实 PAM）验证。

## 前置条件

- Linux + systemd（socket activation、`systemd-tmpfiles`）；
- x86_64 或 aarch64；
- PAM（`/etc/pam.d`）——缺失时 Helper 的二次认证 fail-closed；
- 可选：`tar`（卸载时备份配置）、`openssl`（不是必需，Helper 会自行生成票据密钥）。

安装脚本**不安装任何依赖包，也不安装 Docker**。缺依赖只影响对应功能。

## 构建

```bash
# 后端（在仓库根目录）
cargo build --release

# 前端（本机需要有 Node ≥ 20.19；产物会被 install.sh 复制）
cd web && npm install && npm run build && cd ..
```

`install.sh` 从 `target/release/` 读取 `ovonas-core`、`ovonas-helper`、`ovocli`，
分别安装为：

| 构建产物 | 安装路径 |
|---|---|
| `target/release/ovonas-core` | `/usr/lib/ovonas/core` |
| `target/release/ovonas-helper` | `/usr/lib/ovonas/root-helper` |
| `target/release/ovocli` | `/usr/bin/ovocli` |
| `web/dist/` | `/usr/lib/ovonas/web/` |

可以用 `OVONAS_BIN_DIR=/path/to/bin` 覆盖二进制来源目录。

## 安装

```bash
# 先看会做什么，不落盘
sudo ./deploy/install.sh --dry-run

# 正式安装（幂等，可重复执行）
sudo ./deploy/install.sh
```

脚本流程：

1. 检查 `uname -m` 与 `/etc/os-release`（Debian/Ubuntu 之外只警告）；
2. 创建系统用户/组 `nas`（`--system --no-create-home --shell nologin`）；
3. 创建目录（`0750`，数据库、备份与日志 `0700`）；
4. 安装 3 个 unit 到 `/etc/systemd/system/`、tmpfiles 到 `/usr/lib/tmpfiles.d/`、
   PAM 到 `/etc/pam.d/ovonas`（内容不同才备份覆盖）；
5. 安装二进制与 `web/dist`（不存在则警告并跳过）；
6. 生成 `/etc/ovonas/config.toml`（`root:nas 0640`）并把 `helper.core_uid`
   替换为 `id -u nas`；**已存在的配置不会被覆盖**；
7. `systemd-tmpfiles --create`、`daemon-reload`、启用 socket、启用并重启 Core。

Dry-run 模式下所有写操作只打印 `[dry-run] …`，可用 `bash -x` 进一步核对。

## 配置要点

配置文件字段与 `crates/ovonas-common/src/config.rs` 一一对应，示例见
`config.example.toml`。安装后最常改的三处：

```toml
[server]
bind = "0.0.0.0:443"       # 对外提供服务；P0 未接 TLS 时先用 127.0.0.1:8443

[helper]
core_uid = 1001            # 必须等于 nas 的 uid；0 会让 Helper 拒绝所有连接

[web]
dist_dir = "/usr/lib/ovonas/web"
```

- `helper.core_uid = 0` 是刻意的 fail-closed：Helper 启动后只接受该 uid 的连接，
  未初始化时拒绝一切请求。
- 修改 `[helper]` 或 `[server]` 后重启 Core；Helper 的配置（socket、票据密钥、
  `core_uid`）变更需要 `systemctl restart ovonas-helper.service`。
- `server.bind` 改成 `<1024` 的端口时，需要给 Core 放行
  `CAP_NET_BIND_SERVICE`（见 unit 内注释），否则改用反向代理。

## 目录与权限

| 路径 | 属主 | 模式 | 用途 |
|---|---|---|---|
| `/etc/ovonas` | nas:nas | 0750 | 配置、证书、catalog |
| `/etc/ovonas/config.toml` | root:nas | 0640 | 部署参数 |
| `/var/lib/ovonas/database` | nas:nas | 0700 | SQLite（文件 0600 由程序负责） |
| `/var/lib/ovonas/{apps,catalog,tasks}` | nas:nas | 0750 | 应用定义、任务 |
| `/var/lib/ovonas/backups` | nas:nas | 0700 | 升级前 DB 备份 |
| `/var/log/ovonas` | nas:nas | 0700 | core/helper/audit 日志（文件 0600） |
| `/run/ovonas` | nas:nas | 0750 | Helper socket 所在目录 |
| `/run/ovonas/helper.sock` | nas:nas | 0600 | 由 socket unit 创建 |
| `/srv/ovonas-data` | nas:nas | 0750 | 存储池默认根目录 |
| `/usr/lib/ovonas` | root:root | 0755 | Core / Helper 二进制、Web 静态资源 |

`tmpfiles.d` 只创建缺失的目录（`d`），不会递归改写已有目录权限——避免误伤
`/srv/ovonas-data` 里的用户数据。安装脚本对骨架目录显式执行 `install -d`。

## Helper 沙箱：默认宽松 / 可选严格

### 默认（宽松）

允许 Helper 在**任意挂载点**工作，这是 P0 的默认行为：

- `ProtectSystem=no`、`ProtectHome=no`、`PrivateDevices=no`、`PrivateMounts=no`；
- 保留 `NoNewPrivileges=yes`、`PrivateTmp=yes`、`LockPersonality=yes`、
  `ProtectKernelTunables=yes`、`ProtectControlGroups=yes`、
  `RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6`；
- `MemoryDenyWriteExecute=no`（要 exec `mount`/`mkfs`/`btrfs` 等外部工具）；
- `SystemCallFilter=@system-service @mount`（`@mount` 提供 `mount/umount2`，
  只写 `@system-service` 会导致挂载被 seccomp 拒绝）；
- 不设置 `User=`，Helper 以 root 运行。

### 严格模式（可选）

前提：所有存储池都位于固定 `pool_root` 下（默认 `/srv/ovonas-data`）。

1. `config.toml` 设置：

   ```toml
   [storage]
   pool_root = "/srv/ovonas-data"
   strict_pool_root = true
   ```

2. 为 Helper 增加 drop-in：

   ```bash
   sudo install -d -m 0755 /etc/systemd/system/ovonas-helper.service.d
   sudo tee /etc/systemd/system/ovonas-helper.service.d/10-strict.conf >/dev/null <<'EOF'
   [Service]
   ProtectSystem=strict
   ProtectHome=yes
   ReadWritePaths=/srv/ovonas-data /var/log/ovonas /run/ovonas
   EOF
   sudo systemctl daemon-reload
   sudo systemctl restart ovonas-helper.service
   ```

   `ProtectSystem=strict` 把整个文件系统挂成只读，只有 `ReadWritePaths`
   可写；`pool_root` 变化时必须同步修改 drop-in。

3. **不要**开启 `PrivateMounts=yes`：挂载会只存在于 Helper 的私有命名空间，
   宿主机上的 SMB/NFS 等服务看不到池。

严格模式不是"只读模式"的替代品：Core 侧的路径校验与系统的系统盘保护仍然生效，
Helper 会独立重新判定目标，不能依赖 Core 传来的解锁状态。

## 认证链路（密码 → 一次性授权）

```text
浏览器                Core (nas)                     Helper (root)
  |  POST /auth/login     |                              |
  |---------------------->| Argon2id 校验 + 服务端会话     |
  |  HttpOnly Cookie     |（8h 绝对 / 30min 闲置）        |
  |<----------------------|                              |
  |                      |                              |
  |  高危操作：输入 sudo 密码                             |
  |  (HTTPS, 只此一次)    |                              |
  |--------------------->| VerifyPassword RPC           |
  |                      |  转发密码，不保存/不写日志      |
  |                      |  用完 zeroize                 |
  |                      |----------------------------->| PAM service `ovonas`
  |                      |                              | pam_authenticate
  |                      |<-----------------------------| 生成一次性票据
  |                      |  票据 = op + target +        |（op/target/digest/
  |                      |  operation_digest + nonce    |  nonce/TTL≈120s，
  |                      |  + expires_at                |  HMAC 签名）
  |<---------------------|                              |
  |  真正的高危 RPC 带票据 |                              |
  |  (Core → Helper)     |----------------------------->| 校验签名/操作/目标/摘要
  |                      |                              | 消费后立即失效
```

要点：

- Core 只做转发，**从不保存密码**；Web 会话与 Helper 授权是两层独立判断。
- Helper 首先用 `SO_PEERCRED` 校验对端 uid == `helper.core_uid`；
  `core_uid=0` 时 fail-closed。
- PAM service `ovonas` 只做密码校验，不复用系统 `sudo` 配置；配置了
  `NOPASSWD` 的用户也必须输入密码。
- 票据绑定操作类型、目标稳定标识（`/dev/disk/by-id/...`，禁止 `/dev/sdX`）
  与操作摘要，TTL 约 120 秒，消费即失效；伪造/过期/目标不符都会被拒绝并记审计。

## 运维

```bash
systemctl status ovonas-helper.socket ovonas-helper.service ovonas-core.service
journalctl -u ovonas-core -f
journalctl -u ovonas-helper -f
systemctl restart ovonas-core.service
systemctl restart ovonas-helper.service

# 校验 Helper 的 sandbox 与运行身份
systemd-analyze security ovonas-helper.service
systemctl show ovonas-helper.service -p User -p AmbientCapabilities
```

## 文件共享协议

### SMB

1. 宿主机安装 Samba（ovoNAS 不自动安装软件包）：
   ```bash
   sudo apt install samba
   ```
2. 运行 `deploy/install.sh` 时，如果存在 `/etc/samba/smb.conf`，脚本会备份后
   追加：
   ```ini
   include = /etc/samba/ovonas.d/ovonas-shares.conf
   ```
   已存在相同 include 时不会重复添加。
3. 在 `config.toml` 把 `[shares].smb_enabled` 改为 `true`，重启 Core/Helper。
4. SMB 用户必须是宿主机 Samba 用户（`smbpasswd -a <宿主机用户名>`）。
   ovoNAS 目前不代管 Samba 密码；请为映射到 `host_uid` 的宿主机用户设置
   Samba 密码后再访问共享。
5. 共享增删改后 Helper 会重写 `/etc/samba/ovonas.d/ovonas-shares.conf` 并执行
   `smbcontrol smbd reload-config`；`reloaded=false` 通常表示 smbd 未运行。

### NFS

1. 宿主机安装 `nfs-kernel-server`（ovoNAS 不自动安装软件包）。
2. `[shares].nfs_enabled = true`；Core 把 NFS 共享写入
   `/etc/exports.d/ovonas.exports`（由 Helper 以 root 写入），并执行
   `exportfs -ra`。
3. 每个共享的 `nfs_clients` 是空格分隔的客户端列表，例如
   `192.168.1.0/24 10.0.0.5`；默认 `*`（请按网络环境收紧）。
4. NFS 使用客户端 UID 映射（`sec=sys`），文件权限由目标 UID/GID 判定；
   ovoNAS 的 `allowed_users/groups` 不参与 NFS 导出过滤。

### WebDAV / FTP

- 在 `[shares]` 打开 `webdav_enabled` / `ftp_enabled` 并设置监听地址；
  两个服务都跑在 Core 进程内，文件 I/O 仍经 Helper。
- 登录使用 ovoNAS 用户名与密码（Argon2 校验）。
- WebDAV URL：`http://<host>:<port>/<共享名>/...`；
  FTP 虚拟根：`/<共享名>/...`。
- 只读共享会拒绝写操作；删除进入回收站，不做永久删除。

## 卸载

```bash
# 默认：删服务与程序，保留 /var/lib/ovonas、/var/log/ovonas、/srv/ovonas-data、nas 用户
sudo ./deploy/uninstall.sh --dry-run
sudo ./deploy/uninstall.sh

# 连数据一起删（危险，需显式确认）
sudo ./deploy/uninstall.sh --purge --yes
```

默认卸载会把 `/etc/ovonas` 打包到
`/var/lib/ovonas/backups/etc-ovonas-<时间戳>.tar.gz` 后再删除，并打印手工清理
数据目录与 `nas` 用户的命令。

## P0 集成注意

- **socket activation**：`ovonas-helper.socket` 按 systemd socket activation 设计
  （`LISTEN_FDS`）。`ovonas-rpc` 已通过 `listenfd` 读取继承 fd（`systemd_listener()`），
  由 `systemd` 保证 socket 属主 `nas:nas`、模式 `0600`；未检测到 `LISTEN_FDS` 时
  helper 回退为自行绑定 `helper.socket`（仅开发/调试）。
  可用 `systemd-analyze verify deploy/systemd/*.service` 检查单元语法。
- **TLS**：`server.tls` 在 P0 只解析不启用，本地 CA 属于 P5。前端 `vite.config.ts`
  的 dev proxy 按任务要求指向 `https://127.0.0.1:8443`；若 Core 尚未启用 TLS，
  开发时把 target 临时改成 `http://127.0.0.1:8443`。
- **数据库**：`/var/lib/ovonas/database/ovonas.db` 由 Core 首次启动创建，
  `install.sh` 不初始化数据库。
