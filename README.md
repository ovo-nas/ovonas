# ovoNAS

社区驱动的开源 Linux NAS 管理套件：不发行独立操作系统，也不接管宿主机，
而是用统一的 API 与管理界面协调 Linux 已有的存储、用户、共享与容器能力。

> Open source, secure, community-driven.

**当前阶段：P0 骨架（2026-12-09）**。规格见 [`ovonas.md`](ovonas.md)，
架构决策见 [`docs/adr/`](docs/adr/README.md)。

## 核心原则

摘自 `ovonas.md` §1，实现中的任何取舍都不得违反：

1. 开源、透明、社区驱动。
2. 核心服务不依赖任何容器运行时。
3. 不擅自修改、转换或迁移用户数据。
4. 不自动接管宿主机软件包管理。
5. 默认安全，但保留高级用户的控制权。
6. 尽可能复用 Linux 原生机制和成熟工具。
7. 所有危险操作必须明确目标、展示影响并获得确认。
8. Web UI、CLI 和其他客户端共用同一套业务 API。
9. 不隐藏底层配置，允许用户查看和编辑原始配置。

一句话概括：**不擅自转换数据，不隐式销毁数据，不绕过用户授权。**

## 仓库结构

ovoNAS 由 **多个独立仓库** 组成，超项目只负责组合、文档与部署（ADR-0018）：

| 路径 | 仓库 | 内容 | 说明 |
|---|---|---|---|
| `crates/ovonas-common` | `ovo-nas/ovonas-common` | 共享契约 | 配置、错误模型、RPC 消息、任务/审计/权限类型；不依赖任何业务 crate |
| `crates/ovonas-rpc` | `ovo-nas/ovonas-rpc` | Core ↔ Helper 传输层 | Unix socket、`SO_PEERCRED`、长度前缀帧、PAM 转发、一次性票据 |
| `crates/ovonas-pam` | `ovo-nas/ovonas-pam` | PAM 密码校验 | 专用 `ovonas` service 校验 sudo 密码；只认证，不碰会话与文件 |
| `crates/ovonas-core` | `ovo-nas/ovonas-core` | 非特权服务 | API server、会话、RBAC、业务编排、Task Manager、Web 静态托管 |
| `crates/ovonas-helper` | `ovo-nas/ovonas-helper` | root 特权服务 | 白名单 RPC、设备安全策略、文件访问、审计（不依赖 `core`） |
| `crates/ovonas-cli` | `ovo-nas/ovonas-cli` | `ovocli` | 只通过 Core 的 `/api/v1` 访问业务 |
| `crates/ovonas-storage` | `ovo-nas/ovonas-storage` | 存储纯逻辑 | 设备发现、文件系统、挂载计划、系统盘判定；不直接执行特权命令 |
| `web/` | `ovo-nas/ovonas-web` | 前端源码 | React + TypeScript + Vite，构建产物随 Core 发布 |
| `deploy/` | 超项目 | 部署资产 | systemd units、socket activation、tmpfiles.d、PAM service、安装脚本 |
| `docs/` | 超项目 | 文档 | 架构审查与 ADR |
| `ovonas.md` | 超项目 | 总规格 | 产品边界与已定契约 |

二进制名：`ovonas-core`、`ovonas-helper`、`ovocli`。
`crates/*` 与 `web/` 是 Git submodule；超项目的 `Cargo.toml` 只是一个便于本地
一次性构建全部 Rust 部件的 workspace，**不是发布物**。

## 当前状态（P0）

| 项目 | 状态 | 备注 |
|---|---|---|
| 多仓库布局 + 子模块 | 已完成 | 7 个 crate + web 各自独立仓库，均打 `v0.1.0` |
| Cargo workspace + CI | 已完成 | 超项目集成 CI + 各子仓库独立 CI |
| `common` 契约 | 已完成 | 配置、错误码、RPC 消息、任务状态机、审计、RBAC 矩阵 |
| `rpc` 传输层 | 已完成 | 帧、`SO_PEERCRED`、HMAC 票据、socket activation、优雅关闭 |
| `pam` 二次认证 | 已完成 | `ovonas-pam` 用专用 PAM service 校验密码；错误密码/锁定/内部错误映射稳定 |
| `helper` 白名单 | 已完成 | `Ping` / `GetSystemInfo` / `VerifyPassword` / `ConsumeTicket` + 审计落盘 |
| `core` API | 已完成 | 登录/登出/会话、RBAC、任务列表与 SSE、审计、OpenAPI、SPA 托管 |
| Task Manager 持久化 | 已完成 | 状态机、重启恢复、目标互斥；执行器留待 P2 |
| SQLite 迁移与升级备份 | 已完成 | `VACUUM INTO` + 7 份保留 |
| 审计 | 已完成 | Core 写 SQLite；Helper 写 JSON Lines，`AuditId` 双写关联 |
| Web UI 最小闭环 | 已完成 | 登录页、系统信息页、API 客户端；lockfile 与 PAM 实现待补 |
| systemd / socket activation / tmpfiles / PAM | 已完成 | `deploy/` 含 unit、socket、tmpfiles、PAM service、安装/卸载脚本 |
| `ovocli` | 已完成 | `status` / `system` / `tasks` / `storage` / `files` / `apps` / `services` / `users` / `audit` / `deps` / `doctor` |
| P1 基础管理 | 已完成 | 用户与组、系统指标、网络、服务状态、依赖检查、审计查询、设置读写 |
| 存储执行层 | 已完成 | 高危 RPC（8 方法）+ 命令白名单 + 设备复检 + Task 执行器；完全清零与 Btrfs 增删待补 |
| 文件访问 | 已完成 | 浏览 / 上传 / 下载 / 新建 / 删除进回收站；Helper 以目标 UID/GID 执行，Core 只流过数据；回收站自动清理与恢复待补 |
| 共享服务 | 基础完成 | SMB（生成 include + reload + smbpasswd 同步）、NFS（exports + exportfs -ra）、WebDAV、FTP；ACL、WebDAV LOCK、FTP TLS 待补 |
| 应用生态 | 基础完成 | Docker/Compose 探测、容器列表、本地 Compose Catalog（app.yaml + 风险扫描）；安装/更新/卸载、Git 拉取与多仓库待补 |

P0 仍在并行开发，上表会随提交变化；以仓库当前代码与 CI 结果为准。

P0 的验收标准（`ovonas.md` §17）：Core 以 `nas` 运行、Helper 以 root 运行、
非 `nas` 进程连 socket 被拒、伪造/过期/目标不符的授权被拒、
NOPASSWD 用户不能绕过重新认证、重启后能看到任务、所有请求有审计。

## 开发快速开始

### 依赖

- Rust stable（`rust-toolchain.toml` 固定，含 `rustfmt` 与 `clippy`；edition 2024 需要 1.85+）
- Node.js 22（仅前端；Core 运行不需要 Node）
- Linux（Helper 的特权路径只能在 Linux 上验证）

### 检出

```bash
git clone --recurse-submodules git@github.com:ovo-nas/ovonas.git
# 已有工作区补子模块：
git submodule update --init --recursive
```

每个部件也可以单独 clone（见各仓库 README），但跨仓库构建需要把它们放在同一父目录下、
保持 `ovonas-*` 的目录名，因为内部依赖是 `path = "../ovonas-common"` 形式。

### 常用命令

```bash
cargo fmt --all
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace --all-targets
cargo check --workspace
```

只改一个部件时，进入该子仓库执行同样的 `fmt` / `clippy` / `test` 即可；
它的 CI 会把依赖仓库并列检出。

### 一键体验 Web UI

```bash
cd web && npm install && npm run build && cd ..
make dev-ui     # 打开 http://127.0.0.1:8443，账号 admin / 密码 ovonas-dev
```

`tools/dev-ui.sh` 会生成 `/tmp/ovonas-dev/config.toml`、启动 helper（dev-auth、当前用户）
与 core，并打印地址与账号；Ctrl-C 停止，数据可随时删除。
这是**本机体验**模式：Helper 不具特权（`[helper].allow_non_root = true`），
二次认证使用静态凭据，不能用于生产。

文件管理需要一个存储池记录。开发模式没有真实块设备，可以创建一个指向
`/tmp/ovonas-dev/pool` 的假池（只用于本机体验）：

```bash
tools/dev-pool.sh
# 然后打开 http://127.0.0.1:8443/#/files/00000000-0000-4000-8000-000000000001/
```

### 多仓库协作

- 跨仓库改动：先在被依赖仓库合并并打 tag（当前基线 `v0.1.0`），再更新依赖方的
  `path`/`tag`，最后在超项目更新子模块指针（`git submodule update --remote` 或手动提交）。
- 子模块指针更新是**独立提交**，便于审计"集成验证用的是哪一版部件"。
- 仓库已发布在 [`github.com/ovo-nas`](https://github.com/ovo-nas)，克隆用 HTTPS 或 SSH：
  `git clone --recurse-submodules git@github.com:ovo-nas/ovonas.git`。
- 网络受限时：
  - HTTPS 不稳定但 SSH 可用（例如 `gh api` 报 `EOF`）：`tools/link-ssh-remotes.sh`
    把子模块 URL 改为 SSH，推送用 `git remote add github git@github.com:ovo-nas/<repo>.git`；
  - 完全离线：`tools/link-local-remotes.sh` 指向 `~/.local/share/ovo-nas-remotes`。
- 推送到 GitHub 组织：`tools/publish-repos.sh`（需 `gh auth login`；
  若 `gh` 被网络干扰，可用 `curl -4` + token 调 API 建仓，再用 SSH 推送）。
- 发布签名密钥与 catalog 签名密钥分开（§19-15），各仓库 tag 必须签名。

### 本地跑 Helper（dev-auth）

`dev-auth` 用静态密码替代 PAM，**只用于本地开发与集成测试，绝不能进入发布构建**。
没有该 feature 时 Helper 默认 fail-closed：所有二次认证都会被拒绝。

```bash
mkdir -p /tmp/ovonas-dev
cat > /tmp/ovonas-dev/config.toml <<'EOF'
[helper]
socket = "/tmp/ovonas-dev/helper.sock"
# 本机开发：允许当前用户连接（生产环境由安装脚本写入 nas 的 uid）
core_uid = 1000
ticket_key_file = "/tmp/ovonas-dev/ticket.key"
ticket_ttl_secs = 120

[logging]
filter = "debug"
audit_log = "/tmp/ovonas-dev/audit.log"
EOF

OVONAS_DEV_USER=root OVONAS_DEV_PASSWORD=devpass \
  cargo run -p ovonas-helper --features dev-auth -- \
  --config /tmp/ovonas-dev/config.toml
```

把 `core_uid` 改成 `id -u` 的输出；`OVONAS_DEV_USER` 必须与请求里携带的管理员用户名一致。
socket 权限固定 `0600`，非该 uid 的进程会被 `SO_PEERCRED` 拒绝——这条在本地也应手动验证一次。

### 前端

```bash
cd web
npm install     # 首次生成 package-lock.json；之后请用 npm ci
npm run dev     # Vite dev server，/api 代理到本地 Core
npm run build   # typecheck + 产物 web/dist，安装时复制到 /usr/lib/ovonas/web
```

CI 的 `web.yml` 只有在 `web/package.json` 与 `web/package-lock.json` 都存在时才执行
`npm ci`；缺 lockfile 时会给出 notice 并跳过，不会把 PR 判红。

## 安全模型概览

```text
浏览器 / ovocli
      │  HTTPS + Cookie/CSRF（CLI 每次输入 sudo 密码）
      ▼
 ovonas-core（用户 nas，非特权）
      │  /run/ovonas/helper.sock（0600，SO_PEERCRED）
      ▼
 ovonas-helper（root，白名单 RPC）
      │
      ├─ 设备/挂载/文件系统操作
      ├─ 用户文件访问（openat + *at，以目标 UID/GID）
      └─ 审计日志
```

- **Core 非特权**：以专用用户 `nas` 运行，不持有 root，不直接执行特权命令，
  永远不以目标用户身份访问用户数据。
- **Helper 是唯一特权执行点**：只接受结构化白名单 RPC，不提供任意 Shell；
  执行前独立复检设备状态与目标标识（禁止 `/dev/sdX` 作为授权目标）。
- **一次性授权**：高危操作要求输入 sudo 密码，Helper 用 PAM service `ovonas` 校验后
  在进程内签发绑定「操作 + 目标 + 摘要 + 120 秒 + nonce」的票据，消费即失效；
  配置了 `NOPASSWD` 的用户同样必须输入密码。详见 [ADR-0002](docs/adr/0002-reauth-via-sudo-password.md)。
- **审计双写**：Core 与 Helper 各写一份，用同一个 `AuditId` 关联，只追加、不修改；
  任务结果不能替代审计。
- **fail-closed**：未初始化（`core_uid = 0`）、未接 PAM、未知 RPC 方法一律拒绝并记录；
  协议中的未知变体为前向兼容而忽略，但必须写审计，保证滚动升级不会互相打挂。

威胁模型与漏洞报告流程见 [`SECURITY.md`](SECURITY.md)。

## 文档索引

| 文档 | 内容 |
|---|---|
| [`ovonas.md`](ovonas.md) | 总规格：产品边界、模块、P0–P5 范围、§21 已定契约 |
| [`docs/架构骨架审查.md`](docs/架构骨架审查.md) | 骨架问题、论证过程与决策依据 |
| [`docs/adr/README.md`](docs/adr/README.md) | ADR 列表、状态与编号规则 |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | 依赖规则、提交规范、必须通过的检查 |
| [`SECURITY.md`](SECURITY.md) | 威胁模型、报告方式、支持版本 |

## 许可证

[AGPL-3.0-or-later](LICENSE)（SPDX：`AGPL-3.0-or-later`）。
网络分发修改后的版本时，必须按 AGPL 提供对应源码。
