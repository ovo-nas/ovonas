<div align="center">

# ovoNAS

**面向 Linux 的轻量、开源、可自托管 NAS 管理套件**

不发行独立操作系统，也不取代宿主机；用一套非特权 Core + root Helper 架构，把 Linux 已有的存储、用户、文件共享、任务与审计能力组织成一个统一、安全、可审计的管理平面。

[![Status: Demo](https://img.shields.io/badge/status-demo-blue?style=flat-square)](#demo-状态)
[![Rust](https://img.shields.io/badge/Rust-edition%202024-orange?style=flat-square&logo=rust)](https://www.rust-lang.org/)
[![React](https://img.shields.io/badge/React-19-149eca?style=flat-square&logo=react)](https://react.dev/)
[![License](https://img.shields.io/badge/license-AGPL--3.0--or--later-green?style=flat-square)](LICENSE)

</div>

---

## 核心原则

> **不擅自转换数据，不隐式销毁数据，不绕过用户授权。**

1. 开源、透明、社区驱动。
2. Core 不依赖容器运行时即可完成存储、文件、用户与共享管理。
3. 不擅自修改、转换或迁移用户数据。
4. 不接管宿主机包管理器。
5. 默认安全，但保留高级用户的控制权。
6. 尽可能复用 Linux 原生机制与成熟工具。
7. 所有危险操作明确目标、展示影响、要求重新认证。
8. Web UI、CLI 与其他客户端共用同一套 `/api/v1`。
9. 不隐藏底层配置，允许用户查看与编辑原始配置。

完整规格见 [`ovonas.md`](ovonas.md)，架构决策见 [`docs/adr/`](docs/adr/README.md)。

---

## Demo 状态

> 这是一个**可实际部署、可端到端体验的 Demo 版本**，已在 Debian 12 KVM 环境完成动态验证；核心安全边界按生产标准设计，但仍存在尚未开放的后续能力（见「已知边界」）。

| 能力 | 状态 | 说明 |
|---|---|---|
| 多仓库架构与独立仓库 | ✅ | 超项目 + 7 个 crate 子仓库 + `ovonas-web` 子仓库 |
| 首次安装引导 / 登录 / 会话 / CSRF | ✅ | 映射宿主机 Linux 账号；Helper PAM 校验密码；内存会话与登录限流 |
| RBAC 与审计 | ✅ | 角色矩阵；Core/Helper 双写审计；审计查询筛选、分页、清空 |
| 存储池管理 | ✅ | ext4 单盘、Btrfs 多盘 + Data/Metadata profile（RAID5/6 禁用）；整盘创建/导入/在线扩容 |
| 存储安全 | ✅ | 稳定标识白名单、系统盘硬锁、强路径校验、危险操作计划校验 |
| 成员盘离线保护 | ✅ | 自动卸载并标记缺失，设置页主页崩溃告警；盘恢复后自动解除 |
| 开机自动挂载 | ✅ | Core 启动时自动挂载上次在线且成员盘齐全的存储池；用户主动卸载/成员缺失的不自动挂 |
| 硬件探测与擦除 | ✅ | SMART 只读探测；签名擦除；内部 Rust 整盘写零 |
| 文件管理 | ✅ | 统一根视图、内部位置栏、固定文件夹、拖拽移动、框选、右键菜单、快捷键 |
| 回收站 | ✅ | 普通删除进回收站；恢复、永久删除、清空；`Ctrl+Z` 撤销普通操作 |
| 后台任务 | ✅ | SQLite 持久化状态机、并发 worker、目标互斥、SSE 进度、右下角任务提示恢复 |
| 文件共享 | ✅ | SMB、WebDAV（PROPPATCH + HTTPS）、FTP / FTPS、NFS 四个协议开关；启用后自动暴露所有在线存储池，不再逐条新建共享；登录用户按系统权限与个人 UUID 目录访问 |
| 文件并发保护 | ✅ | 路径锁、上传租约、原子写入、流式读写 |
| 设置页面 | ✅ | 全宽工作区 + 内部分类：关于 / 系统（基础设置、网络接口、系统服务）/ 日志 / 用户 / 存储 |
| 依赖检查 | ✅ | 只读探测，只给发行版安装提示，不执行包管理器 |
| 用户态 Podman 运行时 | ✅ | 每用户映射 Linux 账号后以 rootless 模式探测 Podman / 镜像 / 容器 / 网络；自动准备按 UID 隔离目录与 subuid/subgid |
| 容器管理 | ✅ | 概览监控图表与健康统计、容器卡片/搜索/日志/启停重启删除/添加容器（端口、环境变量、卷、命令、重启策略、自动启动）、资源统计 |
| Compose 项目 | ✅ | 项目管理、新建 compose.yaml 并启动、启动/停止/重启/删除，使用 podman-compose 在用户态目录执行 |
| 本地镜像 / 镜像仓库 | ✅ | 本地镜像列表/删除/运行容器/拉取；Docker Hub 公共镜像搜索、下载统计、分页、拉取；配置 1ms 加速源时自动使用其搜索接口获取列表 |
| 网络与运行时设置 | ✅ | Podman 网络列表/创建/删除；加速源（Docker Hub 官方默认源常驻、registries.conf、拖拽排序、恢复默认）、代理（含密码保存不回显）、启用/停用服务、开机自动启动托管容器；**存储位置选择**（系统默认 / 已挂载存储空间，自动迁移容器与镜像数据） |
| 应用商店 | ✅ | 本地 Compose Catalog 浏览、风险预审；安全子集内安装/更新/卸载（后台任务 + 票据绑定 Compose SHA-256） |
| Podman 自动安装 | 🟡 | 不自动安装；依赖检查提示 `podman` / `uidmap` / `crun` / `podman-compose`，由宿主机包管理器安装 |
| 审计日志归档 | ✅ | 策略持久化到 SQLite；按体积/时间自动归档或手动立即归档，导出 JSONL 到服务端备份目录并保留份数；追加式 JSONL 日志不截断 |
| 系统更新 / 备份分发 / 本地 CA 与证书轮换 | ⏳ | 后续计划；管理面已内置 TLS，本地 CA/证书自动轮换待补 |

### 已知边界

- **用户态 Podman 边界**：只管理当前登录用户映射 Linux 账号下的 rootless Podman 命名空间（该命名空间内所有容器均可管理）；支持创建/拉取/Compose/网络/镜像/加速源/代理；不提供 exec、任意 Podman 参数或 `--privileged`；不自动安装 Podman。
- **应用商店边界**：只读取管理员预置的本地 Catalog，校验 Compose 安全子集（禁止特权、host 网络/PID、cap_add、devices、bind mount、build/env_file、变量占位）；不支持 Git 拉取、GPG 验签、变量展开/.env/Override 合并；安装失败不会留下已安装记录。
- **审计日志归档**：归档的是 SQLite 可查询审计表，导出到服务端固定的 `<database.backup_dir>/audit/`；追加式 JSONL 留痕文件保持只追加，不移动/截断。清空日志会同时写入一条 `audit.clear` 记录。
- **WebDAV LOCK**：当前为进程内锁，不能跨重启持久化；PROPPATCH 死属性已持久化到 SQLite。
- **NFS**：使用 `sec=sys`（客户端 UID 映射）；NFS 不做用户/组过滤，`nfs_clients` 必须显式填写 IP/CIDR。
- **Btrfs**：支持多盘、Data/Metadata profile 与在线添加空闲磁盘扩容；RAID5/6 禁用；设备移除/Balance/替换尚未开放。
- **Core TLS**：Core 管理面提供内置 HTTPS（`[server.tls]`）；非回环 `server.bind`、WebDAV、FTP 未启用 TLS 时配置校验直接拒绝启动。回环部署可保持 HTTP + 本地 HTTPS 反向代理。

---

## 架构总览

```text
浏览器 / ovocli
      │  /api/v1 (JSON, Cookie + CSRF) / SSE 任务进度
      ▼
ovonas-core  ──非 root（nas）──
      ├─ session / RBAC / reauth 票据转发
      ├─ TaskManager（SQLite 状态机 + 并发 worker）
      ├─ FileAccess / StorageMonitor / Shares / Audit
      ├─ WebDAV & FTP 内置服务（文件 I/O 仍经 Helper）
      └─ HelperClient
             │  Unix socket 0600，SO_PEERCRED，长度前缀帧
             ▼
ovonas-helper ──root──
      ├─ 白名单 RPC（77 个方法，禁止任意 Shell）
      ├─ 存储安全复检 / 命令白名单执行
      ├─ openat + *at 文件访问（切换目标 UID/GID）
      ├─ SMB / NFS 配置生成与服务重载
      ├─ PAM 登录/二次认证 + Linux 密码同步（chpasswd）+ 一次性 HMAC 票据
      └─ 审计日志（SQLite + JSONL）
```

### 仓库结构（多仓库 + submodule）

| 路径 | 仓库 | 职责 |
|---|---|---|
| `crates/ovonas-common` | `ovo-nas/ovonas-common` | 共享契约：配置、错误模型、RPC 类型、任务/审计/权限/摘要 |
| `crates/ovonas-rpc` | `ovo-nas/ovonas-rpc` | Unix socket、`SO_PEERCRED`、帧协议、PAM 转发、HMAC 票据 |
| `crates/ovonas-pam` | `ovo-nas/ovonas-pam` | 专用 `ovonas` PAM service 密码校验 |
| `crates/ovonas-storage` | `ovo-nas/ovonas-storage` | 纯逻辑：设备发现、SMART、文件系统命令计划、挂载解析、系统盘判定 |
| `crates/ovonas-helper` | `ovo-nas/ovonas-helper` | root 特权执行服务：白名单 RPC、存储/文件/共享/身份/系统探测 |
| `crates/ovonas-core` | `ovo-nas/ovonas-core` | 非特权服务：API、认证、RBAC、任务、共享服务、审计、Web 托管 |
| `crates/ovonas-cli` | `ovo-nas/ovonas-cli` | `ovocli`：只通过 Core `/api/v1` 操作 |
| `web/` | `ovo-nas/ovonas-web` | React 19 + TypeScript + Vite 7 + TanStack Query 前端 |
| `deploy/` | 超项目 | systemd units、socket activation、tmpfiles、PAM service、安装脚本 |
| `docs/` | 超项目 | 架构、安全审计、ADR、审查记录 |

---

## 快速体验

### 开发环境一键体验

要求：Linux + Rust stable（`rust-toolchain.toml`，edition 2024）+ Node.js ≥ 20.19。

```bash
git clone --recurse-submodules git@github.com:ovo-nas/ovonas.git
cd ovonas

cd web && npm ci && npm run build && cd ..
make dev-ui
# 打开 http://127.0.0.1:8443，账号 admin，密码由脚本随机生成并打印（也可设 OVONAS_ADMIN_PASSWORD 指定）
```

`tools/dev-ui.sh` 使用临时目录生成开发配置，启动非特权 Helper 与 Core；Ctrl-C 后数据可随时删除。**开发模式（dev-auth / allow_non_root）不能用于生产。**

### 构建

```bash
# 后端
cargo build --release -p ovonas-core -p ovonas-helper -p ovonas-cli

# 前端
cd web && npm ci && npm run build && cd ..
```

### 部署到 Debian

```bash
sudo ./deploy/install.sh --dry-run    # 先查看会做什么
sudo ./deploy/install.sh              # 幂等安装
sudo systemctl status ovonas-core ovonas-helper.socket
```

安装脚本会创建 `nas` 系统用户、目录骨架、systemd units、tmpfiles 与 `/etc/pam.d/ovonas`，并把二进制安装到 `/usr/lib/ovonas/`、Web 静态资源安装到 `/usr/lib/ovonas/web/`。首次打开页面会进入**首次安装引导**创建管理员账号。

完整的目录权限、服务配置、共享配置与故障排查见 [`deploy/README.md`](deploy/README.md)。

---

## 功能与交互亮点

### 存储池

- 设备发现只使用 `/dev/disk/by-id/...` 等稳定标识，禁止用 `/dev/sdX` 作为授权目标。
- ext4 单盘池与 Btrfs 多盘池（Data/Metadata profile）；系统盘、包含系统数据的盘与未知归属设备默认硬锁。
- 创建/导入/挂载/卸载/Scrub/擦除/删除存储池全部经过「计划 → 二次认证 → 后台任务」；已挂载的 Btrfs 池可在线添加空闲磁盘扩容。
- 删除存储池合并为单一操作：卸载、擦除成员盘签名并删除记录，磁盘回到未使用状态。
- 成员盘离线自动卸载、标记状态并产生主页告警；磁盘恢复后自动解除并允许重新挂载。
- Core 启动时自动挂载上次处于在线状态且成员盘齐全的池（幂等；已挂载同 UUID 时跳过），用户主动卸载或成员缺失的池不会自动挂载，失败记审计并保持未挂载状态。
- 严格模式可通过 `storage.strict_pool_root = true` 将挂载路径限制在 `pool_root` 下。

### 文件管理

- 全宽工作区 + 左侧位置栏：所有文件夹、回收站、固定文件夹。每个用户在存储池内拥有独立的 `<用户 UUID>/` 私有目录（0700），文件管理只展示当前用户目录内的文件夹与数据，管理员也只能看到自己的目录。
- 固定文件夹支持拖入固定、上下拖动排序、点击跳转、拖文件到固定项直接移动。
- 支持 `Ctrl/Shift` 多选、`Ctrl+A` 全选、`Ctrl+C/X/V` 复制/剪切/粘贴（可跨池）、框选、拖拽移动、右键菜单。
- `Delete` 普通删除进入回收站且无需重新认证；`Shift+Delete` 永久删除/清空回收站需要 `file.purge` 票据。
- 剪切/移动完成后源路径进入回收站（不再永久删除，避免绕过 `file.purge` 二次认证）。
- `Ctrl+Z` 撤销上传、新建文件夹、重命名、普通删除、回收站恢复、复制/剪切/移动（永久删除不可撤销）。

### 用户与权限

- 设置 → 用户支持新建、编辑、删除用户：可修改用户名（登录名）、显示名/昵称、密码、角色权限、禁用状态及宿主机 UID/GID。
- 修改用户名或宿主机 UID/GID 需要 `user.update` 重新认证并同步 Helper 身份映射；映射同步失败会回滚本次用户更新，避免 Core 与 Helper 不一致。
- 修改密码、角色、禁用状态或用户名后会吊销该用户现有会话；新密码/用户名立即生效，删除用户仍需要 `user.delete` 二次认证。
- **统一 Linux 账号与密码**：每个 ovoNAS 用户对应宿主机 Linux 账号；Web/API 登录、WebDAV、FTP 与高危操作二次认证全部由 Helper 走 PAM 校验该 Linux 账号密码，修改密码通过 Helper `chpasswd` 同步修改 Linux 账号，并同步 Samba 密码。Core 数据库不保存密码哈希。
- **用户生命周期同步 Linux**：创建用户时 UID/GID 自动分配并在弹窗中只读展示（也可在编辑时调整）；Helper 创建同名 Linux 用户与主组（已存在同名账号或 GID 被占用时拒绝，禁止接管既有账号）；改名同步 `usermod -l` / `groupmod -n`；修改 UID/GID 同步 `usermod -u` / `usermod -g` / 必要时 `groupmod -g` 或 `groupadd`；删除用户同步 `userdel` 并清理私有主组，不删除用户文件；修改 UID/GID 不会自动递归 `chown` 已有文件；ovoNAS 共享用户组仍为逻辑组，尚未同步为 Linux 附加组。
- 首次安装创建的 `admin` 即受保护的**超级管理员**（旧安装升级时自动将最早启用的管理员设为超级管理员，全局最多一个）：不可删除、不可禁用、不可降级为其他角色；可修改昵称、密码与用户名，界面会显示「超级管理员 · 受保护」并禁用对应控件。

### 共享与协议

- SMB：Helper 生成 `/etc/samba/ovonas.d/ovonas-shares.conf`，`smbcontrol smbd reload-config` 重载；用户密码通过 `smbpasswd` 同步。
- NFS：`/etc/exports.d/ovonas.exports` + `exportfs -ra`，只允许显式客户端列表。
- WebDAV：`dav-server`，支持 PROPPATCH 死属性持久化与可选 TLS；认证使用映射 Linux 账号的 PAM 密码。
- FTP：`libunftp`，块级流式读写，支持可选 FTPS；认证同样使用映射 Linux 账号的 PAM 密码。

### 任务与提示

- Task Manager：SQLite 持久化、并发 worker、同一目标互斥、SSE 进度、重启后中断恢复。
- 所有任务进度统一显示在右下角：复制/移动/存储操作/运行时探测等任务自动恢复；完成后显示约 2 秒读条并自动消失。
- 右下角提示按层级堆叠：任务提示 → 撤销提示 → 操作结果提示，自动避让。
- 操作结果提示约 2 秒自动隐藏；刷新后未结束任务仍会从 Core `/tasks` 恢复显示。

### 审计与设置

- 审计日志双写 SQLite + JSONL，查询支持结果/类别过滤、分页、总数与详情展开；清空与归档策略修改/立即归档需要管理员二次认证。
- 设置页采用与文件管理一致的全宽工作区 + 内部分类栏：**关于 / 系统 / 日志 / 用户 / 文件共享 / 存储**；系统页提供主机名与会话闲置超时编辑（写回 config.toml 并审计）、网络接口/速率/MTU、IPv4/IPv6 自动或手动、默认/多网关、DNS 与 DoT/DoH、性能模式配置（二次认证 + 120 秒 commit-confirm 自动回滚）与 systemd 服务状态。
- 依赖检查只做只读探测，明确列出缺失项与建议安装命令，不自动执行包管理器（容器能力探测 Podman / podman-compose / setpriv）。
- 容器管理采用用户态 Podman：按当前登录用户映射的 Linux 账号以 rootless 身份运行，Helper 通过固定白名单模板与 `setpriv --init-groups` 执行；容器/镜像变更需二次认证票据。

---

## 安全模型

```text
不可信输入：浏览器 / 网络 / Catalog / 上传文件 / 被管理磁盘
────────────────────────────────────────────
Core（nas，非特权）：处理业务与不可信输入，不直接执行特权命令
────────────────────────────────────────────
Helper（root）：只信 SO_PEERCRED + PAM 校验 + 白名单 + 独立复检
```

- **Core 永不碰 root**：所有特权操作走 Helper；Core 不直接访问用户文件。
- **一次性授权**：高危操作输入账号密码 → Helper 通过 PAM `ovonas` 校验映射的 Linux 账号密码 → 签发绑定 `op + target + digest + nonce + TTL≈120s` 的 HMAC 票据 → 消费即失效。
- **票据防绑定**：前端、Core、Helper 使用同一套 `operation_digest` 规则（规范化 JSON + SHA-256）；目标只能是稳定标识或池 UUID。
- **文件安全**：Helper 用 `openat` / `*at` 与 `O_NOFOLLOW` 防路径穿越、符号链接逃逸；通过 `CredentialGuard` 临时切换 `fsuid/fsgid/groups` 执行，结束后恢复。
- **回收站隔离**：`.ovonas-trash` 根目录 root:root `0711`，用户子目录 `0700`；普通列表与直接路径访问都屏蔽回收站目录。
- **任务安全**：长时间操作不阻塞 API，任务日志/审计不保存票据与密码明文。
- **依赖与运行时**：Helper 命令白名单不含包管理器；Core 不会自动安装 Podman 或修改宿主机软件包。容器以映射 Linux 用户的 rootless Podman 运行，不依赖 Docker 或特权容器守护进程；托管容器才允许启停/删除，外部容器只读展示。Helper 以 `setpriv --init-groups` 切换到目标用户执行固定 Podman 模板，并在删除用户时清理该 UID 的容器/镜像状态，防止 UID 复用继承。

详细漏洞报告流程见 [`SECURITY.md`](SECURITY.md)；审计报告见 [`docs/security-audit-2026-12-16.md`](docs/security-audit-2026-12-16.md)。

---

## 常用开发命令

```bash
make check       # cargo fmt --check + clippy -D warnings + test
make test        # 全 workspace 测试
make build       # release 构建 Core / Helper / CLI
make web         # 构建前端 dist
make dev-ui      # 一键启动本机体验实例
```

单独开发某个 crate 时可在对应子仓库运行同样的 fmt / clippy / test；CI 会自动并列检出依赖仓库。跨仓库改动遵循「依赖仓库先合并打 tag → 依赖方更新 → 超项目更新子模块指针」。详见 [`CONTRIBUTING.md`](CONTRIBUTING.md)。

---

## 文档索引

| 文档 | 内容 |
|---|---|
| [`ovonas.md`](ovonas.md) | 产品规格、边界与 §21 契约 |
| [`docs/architecture.md`](docs/architecture.md) | 当前实现架构总览（模块、RPC、路由、数据模型、安全与限制） |
| [`docs/adr/README.md`](docs/adr/README.md) | 21 条 ADR：架构与不可逆决策索引 |
| [`docs/架构骨架审查.md`](docs/架构骨架审查.md) | 早期架构骨架审查与论证记录 |
| [`docs/security-audit-2026-12-16.md`](docs/security-audit-2026-12-16.md) | 安全审计、修复与 KVM 动态验证 |
| [`deploy/README.md`](deploy/README.md) | Debian 部署、systemd、PAM、共享服务与排障 |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | 贡献指南、依赖规则与检查清单 |
| [`SECURITY.md`](SECURITY.md) | 威胁模型、漏洞报告流程与部署最小要求 |
| [`crates/ovonas-common/README.md`](crates/ovonas-common/README.md) | 共享契约 |
| [`crates/ovonas-rpc/README.md`](crates/ovonas-rpc/README.md) | Core ↔ Helper RPC 传输层 |
| [`crates/ovonas-pam/README.md`](crates/ovonas-pam/README.md) | PAM 二次认证实现 |
| [`crates/ovonas-storage/README.md`](crates/ovonas-storage/README.md) | 存储纯逻辑库 |
| [`crates/ovonas-helper/README.md`](crates/ovonas-helper/README.md) | Root Helper 特权服务 |
| [`crates/ovonas-core/README.md`](crates/ovonas-core/README.md) | Core 非特权服务 |
| [`crates/ovonas-cli/README.md`](crates/ovonas-cli/README.md) | 统一 CLI `ovocli` |
| [`web/README.md`](web/README.md) | 前端架构、路由与设计语言 |

---

## 路线图

- [x] 用户态 Podman Runtime：容器/镜像管理、启停重启删除、日志、按用户 rootless 隔离与票据校验
- [x] Compose 项目管理（podman-compose：新建/启动/停止/重启/删除）
- [x] 应用商店 Catalog 一键部署/更新/卸载（本地 Catalog + Compose 安全子集 + 票据/任务）
- [x] 审计日志归档：SQLite 策略、后台周期检查、手动立即归档、JSONL 导出与保留份数
- [x] Core 内置 HTTPS 管理面（`[server.tls]`）；后续：本地 CA 与证书轮换
- [ ] Btrfs 设备移除、替换与 Balance
- [ ] 完整备份/恢复与发布物签名分发
- [x] 系统设置页（基础设置、网络配置 commit-confirm、文件共享协议开关、systemd 服务状态）；原始配置编辑器仍保持白名单 PATCH
- [x] 存储池全生命周期、Btrfs 在线扩容、离线自动卸载与主页告警
- [x] 文件管理、回收站、后台任务、撤销与拖拽固定
- [x] SMB / NFS / WebDAV(HTTPS) / FTP(FTPS) 四协议开关；启用后自动暴露在线存储池，登录用户按系统权限与个人 UUID 目录隔离访问；支持热启停 WebDAV/FTP 与即时重载 SMB/NFS
- [x] 审计日志筛选/分页/清空与设置子页拆分


---

## 用户态 Podman 容器管理

- **模型**：每个 ovoNAS 用户映射到宿主机 Linux 账号；Helper 以该 UID/GID 执行 rootless Podman（`setpriv --init-groups`），配置/运行目录按 UID 隔离在 `/var/lib/ovonas-runtime/<uid>`、`/run/ovonas-runtime/<uid>`；容器/镜像数据默认位于 `<uid>/.local/share/containers/storage`，也可在概览「存储位置」中切换到已挂载的 ovoNAS 存储空间；不依赖 Docker/Podman 守护进程。
- **宿主机依赖**：需自行安装 `podman`、`uidmap`、`crun`（Debian/Ubuntu：`sudo apt install podman uidmap crun podman-compose`）。Helper 首次访问某用户时自动补充 `/etc/subuid`、`/etc/subgid` 的 65536 从属 ID 区间（保留已有条目）。
- **管理页面**：`#/containers/{overview,containers,compose,images,registry,networks}`（旧 `#/docker` 自动兼容），所有变更需二次认证与一次性票据。
- **管理能力**：概览（健康统计、CPU/内存/网络实时图表、服务开关、自动启动）、容器（+添加容器、日志、启停重启删除、CPU/内存/网络统计）、Compose（新建/启动/停止/重启/删除）、本地镜像（拉取/运行/删除）、镜像仓库（Docker Hub 搜索/下载/分页）、网络（创建/删除）、加速源/代理设置；所有变更操作均需二次认证票据与固定命令模板。
- **用户态存储与清理**：Compose 文件保存在 `<state_dir>/<uid>/compose/<project>/compose.yaml`；默认容器存储位于系统盘，可在概览「存储位置」中选择任意已挂载 ovoNAS 存储空间（写入池内 `.ovonas/runtime/<uid>`，通过用户态 `storage.conf` 指定 graphroot；`.ovonas` 是内部目录，文件管理/WebDAV/FTP 均隐藏并禁止访问；上传中断遗留的 `.ovonas-upload-*` 临时文件同样隐藏并禁止通过文件接口访问）；切换时停止容器并由受控用户态 `cp -a` 迁移现有容器/镜像。代理密码仅保存在 Helper 的 root 0600 偏好文件中（API 只返回 `has_password`）；删除用户时会清理该用户的容器/镜像、偏好及所选存储空间下的运行时数据，防止 UID 复用继承。
- **systemd 说明**：Helper 要调用 setuid 的 `newuidmap` 并在 user namespace 中创建容器，因此 unit 关闭 `NoNewPrivileges` 并放行 `seccomp`、`sethostname`、`setdomainname`；其余沙箱约束保持，详见 `deploy/README.md`。

---

## 安全加固补充（2026-12-19）

根据静态安全审查已完成优先修复：二次认证强制绑定当前会话用户且 Helper 未映射直接 fail-closed（含限流键归一化）；首次安装令牌（root `0600` `/var/lib/ovonas/setup-token`）；挂载点/池根目录逐级 `openat(O_NOFOLLOW|O_DIRECTORY)` 与 fd `fchown/fchmod`；回收站元数据 `O_NONBLOCK` + 仅普通文件 + 8 KiB 上限并在切换身份后读取；NFS 默认拒绝并要求明确客户端/CIDR（禁止 `*`、不支持按用户组过滤）；Helper 文件权限只采用 NSS 组不信任 Core GID；WebDAV/FTP/SMB 共享统一按系统权限与个人 UUID 目录隔离（不再配置共享级 ACL）；分区目标补充父盘/其他分区占用校验；空设备列表文件系统 UUID 校验 fail-closed；文件转移任务要求 FileRead+FileWrite 且核对所有者；任务列表/详情/SSE 对非管理员按 owner 过滤；文件传输会话绑定 `user_id`、按用户 16 并发上限并把 I/O 移出全局会话锁；设置写回默认禁用本地回退；禁止接管既有 Linux 账号/复用既有 GID；CLI 会话文件安全打开/原子替换；Web 静态安装拒绝符号链接并先清理旧文件；PAM 模板改为最小 `pam_unix` 栈；CSP/nosniff/X-Frame-Options/Referrer-Policy；WebDAV SQL LIKE 转义与站点外链协议校验；Helper 身份映射临时文件创建即 0600。

残余项已继续收敛：Core 管理面内置 TLS（`[server.tls]`），非回环 `server.bind`、WebDAV、FTP 在未启用 TLS 时配置校验直接拒绝；审计 JSONL 改为 `root:nas 0620` + `chattr +a` 只追加，Core 清空只删可查询表不再截断 JSONL；票据已消费 nonce 持久化到 root `0600` `helper-ticket.consumed`（Helper 重启后仍防重放）；CLI 会话文件、dev-ui 随机临时目录/随机密码、批量删除预检+两阶段暂存（校验/重命名失败可回滚）均已修复。

---

## 许可证

[AGPL-3.0-or-later](LICENSE)（SPDX：`AGPL-3.0-or-later`）。

网络分发修改后的版本时，必须按 AGPL 提供对应源码。


## 文件管理目录模型（补充）

- 用户文件根目录不按存储池挂载，也不列出池根散落文件；统一根只展示顶层文件夹，每个文件夹属于一个存储池（新建文件夹时选择）。
- 文件上传只能发生在文件夹内，根目录不提供上传入口；进入文件夹后可使用完整上传、下载、复制/移动、回收站与后台任务。
- 左侧栏不再列出存储池挂载入口，仅保留所有文件夹、回收站与固定文件夹；面包屑也不显示存储池作为额外层级，仅以标签标注文件夹所属存储池。
