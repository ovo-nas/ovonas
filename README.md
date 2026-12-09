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

| 路径 | 内容 | 说明 |
|---|---|---|
| `crates/common` | 共享契约 | 配置、错误模型、RPC 消息、任务/审计/权限类型；不依赖任何业务 crate |
| `crates/rpc` | Core ↔ Helper 传输层 | Unix socket、`SO_PEERCRED`、长度前缀帧、PAM 转发、一次性票据 |
| `crates/core` | 非特权服务 | API server、会话、RBAC、业务编排、Task Manager、Web 静态托管 |
| `crates/helper` | root 特权服务 | 白名单 RPC、设备安全策略、文件访问、审计（不依赖 `core`） |
| `crates/cli` | `ovocli` | 只通过 Core 的 `/api/v1` 访问业务 |
| `crates/storage` | 存储纯逻辑 | 设备发现、文件系统、挂载计划、系统盘判定；不直接执行特权命令 |
| `web/` | 前端源码 | React + TypeScript + Vite，构建产物随 Core 发布 |
| `deploy/` | 部署资产 | systemd units、socket activation、tmpfiles.d、PAM service、安装脚本 |
| `docs/` | 文档 | 架构审查与 ADR |
| `ovonas.md` | 总规格 | 产品边界与已定契约 |

二进制名：`ovonas-core`、`ovonas-helper`、`ovocli`。

## 当前状态（P0）

| 项目 | 状态 | 备注 |
|---|---|---|
| Cargo workspace + CI 骨架 | 已完成 | `fmt` / `clippy` / `test` / x86_64+aarch64 四类 job |
| `common` 契约 | 已完成 | 配置、错误码、RPC 消息、任务状态机、审计、RBAC 矩阵 |
| `rpc` 传输层 | 已完成 | 帧、`SO_PEERCRED`、HMAC 票据；PAM 生产实现待独立 crate（当前 fail-closed） |
| `helper` 白名单 | 基本完成 | `Ping` / `GetSystemInfo` / `VerifyPassword` / `ConsumeTicket` + 审计落盘 |
| `core` 模块 | 进行中 | 数据库、会话、任务、审计模块已落地；二进制入口与 HTTP 路由仍在收尾 |
| Task Manager 持久化 | 进行中 | 状态机与表结构已定义，调度与 SSE 待接 |
| SQLite 迁移与升级备份钩子 | 进行中 | `migrations/0001_init.sql` 已入库，升级前备份流程待补 |
| 审计双写 | 部分完成 | Core 与 Helper 均有写入模块，跨进程 `AuditId` 关联待端到端验证 |
| Web UI 最小闭环 | 进行中 | 登录页、系统信息页、API 客户端脚手架已就位，lockfile 待提交 |
| systemd / socket activation / tmpfiles / PAM | 初版完成 | `deploy/` 已有 unit、socket 与 `pam.d/ovonas`，安装脚本待写 |
| `ovocli` | 待开始 | 入口尚未实现 |

P0 仍在并行开发，上表会随提交变化；以仓库当前代码与 CI 结果为准。

P0 的验收标准（`ovonas.md` §17）：Core 以 `nas` 运行、Helper 以 root 运行、
非 `nas` 进程连 socket 被拒、伪造/过期/目标不符的授权被拒、
NOPASSWD 用户不能绕过重新认证、重启后能看到任务、所有请求有审计。

## 开发快速开始

### 依赖

- Rust stable（`rust-toolchain.toml` 固定，含 `rustfmt` 与 `clippy`；edition 2024 需要 1.85+）
- Node.js 22（仅前端；Core 运行不需要 Node）
- Linux（Helper 的特权路径只能在 Linux 上验证）

### 常用命令

```bash
cargo fmt --all
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace --all-targets
cargo check --workspace
```

> P0 仍在并行开发：部分 crate 的二进制入口可能尚未落地，`--workspace` 全量构建
> 会报 `main function not found`，这是预期状态，不是环境问题。可先用
> `cargo test -p ovonas-common -p ovonas-rpc -p ovonas-helper` 验证已完成部分。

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
