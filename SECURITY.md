# 安全策略

ovoNAS 以 root Helper 执行特权操作，安全问题的后果通常是**数据丢失或主机沦陷**。
请认真阅读威胁模型后再判断某个行为是否属于漏洞。

## 威胁模型

### 资产

| 资产 | 位置 | 泄露/破坏的后果 |
|---|---|---|
| 用户数据 | 各存储池挂载点 | 不可恢复的丢失、隐私泄露 |
| 管理员凭据 | 用户的 sudo 密码、Web 会话 | 主机 root、全部数据 |
| Helper 票据签名密钥 | `/var/lib/ovonas/helper-ticket.key` | 伪造高危操作授权 |
| ovoNAS 管理状态 | SQLite、`config.toml`、证书、catalog 密钥 | 配置被篡改、信任链被替换 |
| 审计日志 | `/var/log/ovonas/` | 无法追责，攻击不可见 |

### 信任边界

```text
不可信：浏览器、网络、catalog 仓库内容、上传的文件、被管理的磁盘内容
────────────────────────────────────────────────────────────
Core（nas，非特权）：处理不可信输入；不可信它声称的身份
────────────────────────────────────────────────────────────
Helper（root）：只信 SO_PEERCRED + PAM 校验 + 白名单 + 目标复检
```

关键假设：

- **Core 可能被攻破**。因此 Helper 不信任 Core 传来的管理员身份，
  高危操作必须携带由 Helper 自己签发的、绑定目标的一次性票据。
- **网络不可信**。管理面必须 HTTPS；HTTP 只做跳转，不承载凭据与 API。
- **Catalog 内容不可信**。GitHub 仓库内容默认视为攻击者可控，靠 GPG commit 验签、
  固定 commit 与 Compose 风险预检约束。
- **磁盘内容不可信**。设备上可能残留任意文件系统/分区表/LUKS 头，解析必须防御性。

### 范围内

- 绕过二次认证（含 `NOPASSWD`、票据重放、目标替换、过期票据、并发消费）。
- 越权：非 `nas` 进程连接 Helper socket；普通用户调用管理员接口；CLI 绕过 RBAC。
- 路径逃逸：`..`、符号链接、挂载点穿越、TOCTOU，导致读写池外文件。
- 系统盘保护失效：通过 API 对根/boot/efi/swap 所在设备执行破坏性操作。
- 注入：RPC 帧、Compose 变量展开、生成的 Samba/NFS 配置、原始配置编辑器。
- 审计缺失或可被篡改（只追加被破坏、Core 与 Helper 记录不一致）。
- 供应链：未验签的 catalog commit 被执行/部署；发布物缺少签名或校验和。
- 凭据泄露：密码进入日志、审计、任务 payload、崩溃信息。

### 范围外

- 已获得宿主机 root 或物理访问权的攻击者。
- 用户自行 `ssh` 修改系统配置造成的故障。
- 用户数据本身的内容安全（ovoNAS 不提供加密；LUKS 由用户自行管理）。
- 第三方容器镜像、应用本身的漏洞（ovoNAS 只负责展示风险与隔离默认值）。
- 拒绝服务式的资源耗尽（除非能绕过授权或影响其他用户数据）。
- 已停止支持的版本。

## 报告漏洞

**不要开公开 issue、不要在讨论区贴 PoC。**

- 首选：仓库的 **GitHub Security Advisories**（"Report a vulnerability"），
  可私密讨论、协作修复并申请 CVE。
- 若该入口暂不可用，请通过仓库所有者公开资料中的私密联系方式联系维护者，
  并在收到确认前不要披露细节。

报告请包含：

1. 受影响版本/commit 与构建方式（是否启用 `dev-auth`）；
2. 部署形态（发行版、是否严格沙箱模式、是否反向代理）；
3. 复现步骤或最小 PoC；
4. 影响评估（能读到什么、能改什么、是否需要已登录）；
5. 建议的修复方向（可选）。

维护者目标：**3 个工作日内确认**，**30 天内给出修复或缓解方案**；
高危问题会先发公告再公开细节。请在修复发布前保持私下沟通。

## 支持版本

| 版本 | 状态 | 安全修复 |
|---|---|---|
| `main`（开发分支） | 开发中 | 是 |
| `0.1.x` | Demo 基线（`main`） | 随 `main` 修复 |
| 更早版本 | 不存在 | — |

当前为 **Demo 基线 `0.1.0`**，尚未发布稳定版；在首个 release 之前，只对 `main` 的最新提交提供修复。
发布后将在此表补充受支持的次版本与支持窗口。

## 部署侧最小要求

- Helper 必须以 root 运行，socket 必须 `0600` 且 `SocketUser=nas`；
  `core_uid` 未初始化时保持 fail-closed，不要为了"先跑起来"改成 0。
- 管理面必须 HTTPS；反向代理只在 `server.trusted_proxies` 中显式列出。
- 不要给 Core 用户 `nas` 任何 sudo 权限，也不要使用 rootful Docker/Podman 或让 Core 访问运行时 socket；容器由 Helper 以映射的普通 Linux 用户身份运行 rootless Podman。
- 启用 `dev-auth` 的构建**只能**用于本地开发与测试，不得对外提供服务。
- 生产环境应使用独立 crate 提供的 PAM 实现；未启用时高危操作会被拒绝（这是预期行为）。
- Helper unit 必须共享宿主机 mount namespace：不要设置 `PrivateTmp=yes`、`PrivateMounts=yes`、`ProtectSystem=strict` 或 `ReadWritePaths=`；`RestrictAddressFamilies` 需包含 `AF_NETLINK` 以支持 `smbcontrol`。用户态 Podman 需要 `NoNewPrivileges=no`（调用 setuid `newuidmap/newgidmap`）与 `SystemCallFilter` 中的 `seccomp sethostname setdomainname`，不要误删；Helper 本身已是 root，切勿把容器以 root 或 `nas` 身份运行。
- 管理面已内置 HTTPS（`[server.tls]`）；任何非回环监听（`server.bind` / WebDAV / FTP）在未启用 TLS 时配置校验会拒绝启动。证书/私钥需妥善保护（建议 `0640 root:nas`），公网可再加反向代理并配置 `[server].trusted_proxies`。
- 定期检查 `/var/log/ovonas/audit.log` 与 Core/Helper 两侧的 `AuditId` 是否对得上。
- 审计清空（`POST /api/v1/audit/clear`）需要 Administrator + 一次性票据，并在清空后写入一条 `audit.clear`；请将审计日志外送/备份后再执行。
- 当前 Demo 中应用商店 Catalog 一键部署/更新/卸载、Podman 自动安装、日志后台归档等接口未开放，不应通过修改前端绕过；成员离线自动卸载是内部 `storage_auto_unmount` RPC，仅允许 lazy umount 并写审计。容器管理只操作当前登录用户映射的 rootless 命名空间；容器创建/启停/删除、镜像拉取/删除、Compose、网络与运行时设置全部使用一次性票据与 Helper 固定命令模板，不提供 exec 或 privileged。
- 不要将 `dev-auth` / `allow_non_root` 构建部署到任何可被他人访问的环境。
