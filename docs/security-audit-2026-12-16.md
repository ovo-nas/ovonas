# ovoNAS 安全审计报告（2026-12-16）

> 历史审计记录。各项的最终修复状态以文末「后续修复」与「Demo 基线补充（2026-12-18）」为准。

- 范围：仓库当前 `main`（`6ccd1b2` 及其工作区修复）、全部 Rust crate、Web 前端、`deploy/`
- 方法：
  1. 源码逐模块审查（RPC/票据/PAM/存储/文件/共享/Core API/systemd/安装脚本）；
  2. 静态扫描（`unsafe`、`Command::new`、`std::fs`、panic/unwrap、权限与路径拼接）；
  3. 在本地 KVM 的 Debian 12（4 vCPU / 4 GiB，systemd + PAM）中做动态验证；
  4. `cargo test --workspace --all-targets`、`cargo clippy --workspace --all-targets -- -D warnings`。

> 本报告中的“已修复”均已在工作区实现并通过测试；标“未修复/残余”的条目仍建议后续处理。
> 动态验证使用独立 VM（`ovonas-audit`），验证后已恢复关键权限设置。

---

## 1. 结论摘要

| 级别 | 数量 | 说明 |
|---|---|---|
| Critical | 3 | 可绕过 PAM 票据、任意文件读、审计日志权限/篡改 |
| High | 8 | 会话吊销、目录属主、NFS 白名单、挂载路径、限流内存、WebDAV/FTP 认证、凭据切换恢复 |
| Medium | 12 | 路径/符号链接加固、FTP REST、共享根 stat、运行时接口鉴权、CORS、密码清零等 |
| Open/剩余 | 7 | settings 写回被沙箱阻止、首次安装无管理员、IdentityPut 无票据、风险扫描可绕过等 |

**没有发现**：SQL 注入、Shell 注入（Helper 不使用 shell）、`unsafe` 代码、直接的路径穿越写入（文件 API / Helper 文件层）。

---

## 2. Critical

### SEC-001 Helper 票据签名密钥可被 `nas` 替换 → 绕过 PAM 伪造任意票据（已修复）

- 位置：`deploy/tmpfiles.d/ovonas.conf`、`deploy/install.sh`、`crates/ovonas-rpc/src/ticket.rs`
- 原因：`/var/lib/ovonas` 属主是 `nas:nas`，`helper-ticket.key` 虽然 0600 root，但 `nas` 拥有目录，可以 `unlink` 后写入已知内容；Helper 启动时只读文件内容，不校验属主/权限/符号链接。
- 动态验证（修复前）：
  - `sudo -u nas` 写入 32 字节 `A` 作为 key；
  - 重启 Helper 后，用该 key 伪造 `disk_wipe` 票据调用 `consume_ticket`；
  - 返回 `{"result":"ticket_accepted", ...}`。
- 修复：
  - `/var/lib/ovonas` 改为 `root:nas 0750`，`nas` 不再能创建/删除其中的 key；
  - `TicketSigner::load_or_create` 拒绝符号链接/非普通文件、拒绝 group/other 权限、使用 `O_NOFOLLOW` 打开、校验长度 ≥ 32 字节；
  - 增加单元测试 `key_file_permissions_and_symlink_are_rejected`。
- 动态复测：同样伪造请求返回 `rpc.ticket_invalid（令牌签名无效）`；`nas` 无法删除/替换 key。

### SEC-002 Catalog 路径穿越与符号链接 → 任意可读文件泄露（已修复）

- 位置：`crates/ovonas-core/src/catalog.rs`
- 原因：
  - `deployment.compose` 直接 `path.join(compose_name)`，`../../../../../etc/ovonas/config.toml` 通过 `starts_with` 词法检查；
  - `scan_dir` 使用 `path.is_dir()` 跟随符号链接目录；
  - `README.md`/compose 读取跟随符号链接。
- 动态验证（修复前）：在 `/var/lib/ovonas/catalog/evil/app.yaml` 设置 `compose: ../../../../../etc/ovonas/config.toml`，普通 ReadOnly 用户可 `GET /api/v1/apps/evil` 得到 5410 字节配置内容（包含 `pam_service`、路径等）。
- 修复：
  - `safe_join` 只允许单个普通文件名，拒绝绝对路径/`..`/子目录；
  - `scan_dir` 跳过符号链接目录与符号链接 `app.yaml`；
  - `read_under` 使用 `canonicalize` 后校验目标仍在 app 目录内；
  - 增加 `safe_join_rejects_traversal` 测试。
- 动态复测：同一恶意 app 返回 `compose_len 0`。

### SEC-003 审计日志权限/属主错误：Core 无法写入且 `nas` 可篡改（已修复）

- 位置：`deploy/tmpfiles.d/ovonas.conf`、`deploy/install.sh`、`crates/ovonas-core/src/audit.rs`、`crates/ovonas-helper/src/audit.rs`
- 原因：
  - `/var/log/ovonas` 为 `nas:nas 0700`，Helper（root）先创建 `audit.log` → `root:root 0644`，Core（nas）打开报 `Permission denied`；
  - 目录属于 `nas`，Core/被攻破的 `nas` 可删除、替换日志（符号链接可诱导 Helper 以 root 追加到任意文件）；
  - 两个进程用 `writeln!` 追加，可能拆分为多次 write 造成 JSONL 交错。
- 动态验证（修复前）：登录后 Core 日志出现 `审计日志文件不可写 ... Permission denied`；`audit.log` 为 `644 root:root`。
- 修复：
  - `/var/log/ovonas` 改为 `root:nas 0750`，`audit.log` 由 tmpfiles/install 预建为 `root:nas 0660`；
  - Core/Helper 打开时使用 `O_NOFOLLOW` + 0660，Helper 必要时 `fchown` 到 `nas` 组；
  - 单行 `write_all` 一次写入；
  - 动态复测：Core 正常追加，`nas` 无法在目录中创建/删除文件。

---

## 3. High

### SEC-004 停用/改密/改角色后旧会话仍有效（已修复）

- 位置：`crates/ovonas-core/src/api/users.rs`
- 验证（修复前）：创建 `bob` 并登录；管理员 PATCH `disabled:true` 后，用 `bob` 的旧 Cookie 请求 `/api/v1/system/info` 仍返回 `200`。
- 修复：`PATCH /users/{id}` 检测密码/角色/停用变更后调用 `sessions.revoke_user(updated.id)`。
- 动态复测：停用后同一 Cookie 返回 `401 auth.unauthenticated`，日志记录 `revoked=1`。

### SEC-005 `/etc/ovonas`、`/run/ovonas`、`/srv/ovonas-data` 属主为 `nas`（已修复）

- 位置：`deploy/tmpfiles.d/ovonas.conf`、`deploy/install.sh`
- 风险：
  - `nas` 拥有 `/etc/ovonas`，可替换 `config.toml`（影响下一次 Helper 重启的严格模式/路径）；
  - 拥有 `/run/ovonas`，可删除/替换 `helper.sock`；
  - 拥有 `/srv/ovonas-data`，可篡改池根目录/符号链接。
- 修复：上述目录改为 `root:nas 0750`；`/var/lib/ovonas` 改为 `root:nas`，仅 `database`/`backups`/`tasks` 归 `nas`；`/var/lib/ovonas/database` 保持 `0700 nas:nas`。
- 动态复测（安装新脚本后）：`sudo -u nas` 无法在 `/etc/ovonas`、`/run/ovonas`、`/var/lib/ovonas`、`/var/log/ovonas` 创建文件；`database` 仍可写。

### SEC-006 NFS `exportfs` 不在命令白名单（已修复）

- 位置：`crates/ovonas-helper/src/commands.rs`
- 现象：`validate_command` 有 `"exportfs"` 分支，但 `ALLOWED_PROGRAMS` 未列出，NFS 应用永远被拒绝（`storage.command_rejected`）。
- 修复：加入 `exportfs`，测试白名单数量更新为 13；并保留 `exportfs` 仅允许 `-ra/-r`。

### SEC-007 存储挂载点保留前缀不完整（已修复）

- 位置：`crates/ovonas-helper/src/commands.rs`、`crates/ovonas-helper/src/policy.rs`、`crates/ovonas-helper/src/files.rs`
- 风险：`validate_mount_point` 只保护 `/proc /sys /dev ... /run`，未保护 `/home /root /var /opt /tmp`；`policy::ensure_mount` 也未拒绝 `..`。恶意/被攻破 Core 可请求把池挂载到 `/home`、`/var/lib/ovonas` 等位置（或严格模式下用 `..` 绕过池根）。
- 修复：补充保留前缀；`policy::ensure_mount` 与文件 `validate_mount` 拒绝包含 `..` 的挂载路径。

### SEC-008 登录限流表可被随机用户名撑爆内存（已修复）

- 位置：`crates/ovonas-core/src/session/login.rs`、`crates/ovonas-helper/src/throttle.rs`
- 风险：`LoginThrottle` 按用户名建条目，永不清理（`prune` 从未调用）；`AuthThrottle` 的 `retain` 保留所有 `failures>0` 条目，仍会无限增长。攻击者可发送大量随机用户名导致 OOM。
- 修复：两个限流器设 `MAX_ENTRIES`（Core 2048 / Helper 1024），超限时只保留锁定条目并淘汰最旧/任意条目，保证内存有界。

### SEC-009 WebDAV / FTP 认证无限流、无审计、可枚举用户名（部分修复）

- 位置：`crates/ovonas-core/src/webdav.rs`、`crates/ovonas-core/src/ftp.rs`
- 风险：Basic/FTP 密码直接 Argon2 校验，没有失败次数限制，攻击者可并发消耗 CPU/内存；用户不存在时直接返回，存在时间侧信道。
- 修复：
  - 复用 Core `LoginThrottle`（按用户名锁定）；
  - 用户不存在时执行 `dummy_verify` 对齐时间；
  - 成功/失败更新限流状态。
- 剩余：WebDAV/FTP 的登录成功/失败尚未写 `audit_events`（Helper 文件操作会写审计）；建议后续补协议认证审计。

### SEC-010 CredentialGuard 失败路径可能把 fsuid/groups/caps 泄漏到线程池（已修复）

- 位置：`crates/ovonas-helper/src/files.rs`
- 风险：原实现先 `setgroups`/`setfsuid`，再读取/清空 caps；若中途 `?` 返回，未构造 guard，阻塞线程会保留切换后的凭据；`caps::read().ok()` 失败后无法恢复 caps。
- 修复：先读取 previous fsuid/fsgid/groups/caps，构造 active guard，再做切换；任何失败由 `Drop` 恢复；caps 读取失败直接拒绝；恢复 caps 失败写 `tracing::error!`。

---

## 4. Medium / 加固项

| 编号 | 位置 | 问题 | 状态 |
|---|---|---|---|
| SEC-011 | `settings.rs` + systemd | `PATCH /settings` 写 `/etc/ovonas/config.toml` 时因 `ProtectSystem=strict` 返回 500 `Read-only file system`（VM 实测）；且原目录属 nas 导致可替换配置 | 目录已改为 root:nas；**配置写入仍未修复**，需新增 Helper 侧受控写配置（带票据/白名单键）或显式 `ReadWritePaths` 方案 |
| SEC-012 | `install.sh` / `ovocli` | 全新安装后没有管理员账号，`ovocli` 也没有创建用户命令；VM 中日志显示“admin_users 为空” | **未修复**（功能缺口）；建议安装脚本或 `ovocli init` 提供首次管理员创建 |
| SEC-013 | `IdentityPut` RPC | Helper 接受 Core 无票据的身份映射更新；Core 被攻破后可把任意 user_id 映射到任意合法宿主机 UID（仍受 NSS/范围/非 root 限制） | 残余风险；目录已保护，但 RPC 无独立授权 |
| SEC-014 | `ftp.rs` | `put` 忽略 `start_pos`，FTP REST 续传会被当成从头写覆盖 | 已修复：非零 `start_pos` 返回 `CommandNotImplemented` |
| SEC-015 | `files.rs` | 共享路径为池根（`path=""`）时 WebDAV/FTP 对共享根 `stat` 失败（`open_parent` 拒绝空路径） | 已修复：Helper `stat` 对空路径返回池根元数据 |
| SEC-016 | `api/runtime.rs` | `/runtime/install` 未提取 `AuthUser`，未认证可调用 | 已修复：要求 `AppManage` |
| SEC-017 | `app.rs` CORS | dev CORS 未允许 `X-Ovonas-Ticket` / `X-Ovonas-Digest`，跨域重新认证/高危操作失败 | 已修复：加入 allow_headers |
| SEC-018 | `commands.rs` | `run_with_stdin_inner` 复制密码到普通 `Vec`，未清零 | 已修复：使用 `Zeroizing<Vec<u8>>` |
| SEC-019 | `ticket.rs` | 已有 key 文件不检查权限/符号链接 | 已修复并加测试（见 SEC-001） |
| SEC-020 | `identity.rs` | 加载不校验文件类型/模式/条目重复/范围；临时文件名可预测 | 已修复：symlink/mode 检查、shape/重复校验、UUID 临时文件 + `O_NOFOLLOW` |
| SEC-021 | `audit.rs` | 两进程 `writeln!` 可能交错；Core 打开不拒绝 symlink | 已修复（见 SEC-003） |
| SEC-022 | `catalog.rs` | 风险扫描仅 substring，`privileged : true`/`privileged: "true"`/YAML alias 可绕过 | **未修复**；建议解析 YAML 后按结构检查 |
| SEC-023 | `api/health.rs` | 公共 health 错误字符串透出 Helper 连接错误（可能含 socket 路径） | **未修复（低）**；建议仅返回稳定错误码 |
| SEC-024 | `nfs.rs`/`shares.rs` | 默认 `nfs_clients="*"`；NFS 不使用 `allowed_users/groups`，仅靠 UID/GID | 设计限制；文档已标注，建议 UI 强制显式客户端列表 |
| SEC-025 | `ftp.rs`/`webdav.rs` | FTP RETR/STOR 512 MiB 内存缓冲；FTP 无 TLS；WebDAV 无 PROPPATCH，FakeLs 内存锁非持久 | 已知限制（ADR-0020） |
| SEC-026 | `settings.rs` | 备份 `config.toml.bak`/临时文件权限与失败回滚依赖目录；若未来允许写入需重新审计 | 未修复（与 SEC-011 一起处理） |
| SEC-027 | `smb.rs`/`nfs.rs` | 原子写临时文件名固定 `.tmp`，并发 apply 可能竞争；配置目录 root-owned 后风险降低 | 建议改用唯一临时文件 + `create_new` |
| SEC-028 | `runtime.rs` | Docker 只读探测直接 `Command::new("docker")`，绕过 `CommandExecutor` 白名单（参数固定、env_clear、超时） | 残余加固项 |
| SEC-029 | `deploy/pam.d/ovonas` | `@include common-auth` 在部分发行版可能包含 `pam_faillock`，与 Core 锁定重复 | 文档已提示；需按发行版确认 |
| SEC-030 | 文件 API/Helper | 路径锁（ADR-0011）尚未实现；并发删除/上传/重命名依赖原子 rename/renameat2 | 完整性风险，建议后续补路径锁 |

---

## 5. 动态验证记录（KVM）

环境：Debian 12（内核 6.1 cloud），4 vCPU / 4 GiB，systemd，`ovonas-core` 以 `nas` 运行、`ovonas-helper` 以 root 运行，PAM service `ovonas`。

| 测试 | 结果 |
|---|---|
| PAM 二次认证（`tester/testpass`） | `POST /auth/reauth` 200，返回票据 |
| 文件 API 列表/上传 | 200，文件以 uid 1000 落盘 |
| 越权读取 root 0600 文件 | `GET /files/content?path=secret.txt` → 403 `auth.forbidden`（Helper fsuid+caps 生效） |
| 伪造票据（替换 key 后） | 修复前 `ticket_accepted`；修复后 `rpc.ticket_invalid` |
| Catalog 路径穿越 | 修复前读到 `/etc/ovonas/config.toml`（5410 字节）；修复后 `compose_len 0` |
| 审计日志 | 修复前 Core `Permission denied`；修复后 Core/Helper 均可追加 |
| 停用用户旧会话 | 修复前 200；修复后 401 |
| `/etc/ovonas`、`/var/lib/ovonas`、`/run/ovonas`、`/var/log/ovonas` 的 nas 写权限 | 修复后全部被拒绝；`/var/lib/ovonas/database` 仍可写 |
| settings PATCH | 返回 500 `配置备份失败：Read-only file system`（见 SEC-011） |
| 新安装管理员 | 日志显示 `admin_users 为空`（见 SEC-012） |

---

## 6. 建议的后续处理顺序

1. **SEC-011**：实现 Helper 侧的配置写回（只接受白名单键 + 独立校验，必要时要求票据），恢复 `/settings` 写入并保持 `/etc/ovonas` root-owned。
2. **SEC-012**：安装脚本/`ovocli init` 提供首管理员创建，避免部署后无法登录。
3. **SEC-013**：给 `identity_put/remove` 增加票据或 root-owned 管理通道，关闭 Core 无票据改映射的残余风险。
4. **SEC-022/026/027/028**：YAML 结构化风险扫描、唯一临时文件、统一 Docker 执行器。
5. **SEC-029/030**：按发行版核对 PAM、补文件路径锁与协议认证审计。
6. 保持 WebDAV/FTP TLS、FTP 流式传输、WebDAV PROPPATCH 等已知功能缺口在后续版本处理。

---

## 7. 后续修复（2026-12-16 第二轮）

- **SEC-011（已修复）**：新增 Helper `ConfigPatch` RPC。Core 的 `/settings` 写回优先交给 Helper 以 root 校验并原子写入；校验规则抽到 `ovonas-common::settings`，Core/Helper 共用白名单（`hostname` / `session_idle_minutes` / `storage.strict_pool_root`）。备份改为 0600，临时文件唯一且 `O_NOFOLLOW`。无 Helper 的测试/开发环境仍走 Core 本地等价实现；生产 systemd 沙箱下由 Helper 落盘。
- **SEC-012（已修复）**：新增首次安装引导。`GET /api/v1/setup/status` 仅返回 `needs_setup`；`POST /api/v1/setup/admin` 只在用户表为空时创建管理员（进程内互斥 + 锁内复查），自动建立会话并写审计；前端新增 `SetupPage`，首次打开自动进入引导。初始化完成后再次调用返回 409。
- **SEC-022（已修复）**：`catalog::scan_risks` 改为 `serde_yaml` 结构化扫描，覆盖 `privileged: "true"`、流式写法、注释规避等；YAML 无法解析时保守告警并回退文本扫描。
- **协议认证审计（已补）**：WebDAV / FTP 登录成功、失败、锁定均写 `auth.webdav.login` / `auth.ftp.login` 审计事件（不记录密码）。
- **共享修复**：`validate_path("")` 现在允许池根共享（之前会误拒）；NFS 客户端列表拒绝控制字符；新增文件共享管理页面（SMB/WebDAV/FTP/NFS 创建、启停、只读切换、删除）。
- **SEC-025（FTP 缓冲已修复）**：FTP RETR/STOR 改为经 Helper 分块会话流式读写，内存占用固定在单块（约 512 KiB × 4 通道缓冲），取消 512 MiB 整文件内存缓冲；TLS 仍未实现。
- 文件共享页面补齐允许用户/用户组授权选择。
- **SEC-028（已修复）**：Docker 只读探测统一走 Helper 命令白名单执行器（`docker` 仅允许 `version --format`、`compose version --short`、`ps -a --format {{json .}}` 四个固定 argv，经 `run_large` 保留完整输出且仍受 4 MiB 上限）；不再在 `runtime.rs` 直接拼装 `tokio::process::Command`。
- **SEC-030（路径锁已补）**：Helper 文件层增加进程内路径锁与上传租约（`files.rs`）：同一路径并发上传返回 `file.conflict`，上传期间父目录重命名/删除/移入回收站被阻止；上传关闭/中止/会话过期自动释放锁；覆盖写、目录删除与重命名在全局操作锁下串行。
- **FTP TLS**：配置 `[server.tls] enabled=true` 且提供 `certificate` / `private_key` 时，内置 FTP 启用 FTPS 并强制控制/数据通道 TLS；缺少证书时拒绝以明文启动（fail-closed）。
- **WebDAV TLS（已补）**：配置 `[server.tls] enabled=true` 且提供 `certificate` / `private_key` 时，内置 WebDAV 服务通过 `tokio-rustls` 提供 HTTPS（证书/私钥加载失败或缺失时拒绝启动明文服务）；未启用时保持原有 HTTP 行为。
- **SEC-013（已修复）**：`IdentityPut` 新映射/变更必须携带 `user.create` 或 `user.update` 票据；Helper 根据 entry 重新计算 `user_identity_digest(op, username, uid, gid)` 后 `verify_and_consume`，不信任 Core 传入的摘要。Core 从 `X-Ovonas-Ticket` 提取票据；前端用户创建改为填写并提交宿主 UID/GID，重新认证摘要绑定 `{username, uid, gid}`。幂等对账无需票据；全新安装身份映射文件不存在时仅允许首条映射无票据（首次管理员引导），写入后关闭例外。修改已有用户的宿主 UID/GID 在 Core 侧同样要求票据。`IdentityRemove` 仍无票据（仅导致 fail-closed 不可用，不构成提权）。
- **WebDAV PROPPATCH（已补）**：启用 `dav-server` 的 `proppatch` 特性并新增迁移 `0006_webdav_properties.sql`；死属性持久化到 SQLite（按 pool + 共享内路径 + 属性名/命名空间唯一），支持 PROPPATCH set/remove、PROPFIND 读取；只读共享拒绝修改；重命名时迁移属性、删除时清理属性。
- 唯一剩余小项：`IdentityRemove` 无独立票据（仅能造成映射被移除、对应文件访问 fail-closed，不构成提权）。


---

## 8. Demo 基线补充（2026-12-18）

- 审计查询扩展：`/audit/events` 支持 `outcome`、`module`、limit/offset 并返回 `total`；清空 `/audit/clear` 需要 `ConfigEdit` 权限 + `audit.clear` 一次性票据（Helper `ConsumeTicket`），清空 SQLite 表和 JSONL 文件后写入一条 `audit.clear` 审计记录。
- 回收站文件权限修复：`.ovonas-trash` 根目录 root:root `0711`，用户目录/元数据目录 `0700`；普通列表与直接路径访问屏蔽 `.ovonas-trash`。
- 文件普通删除不再要求二次认证（仅移入回收站）；永久删除/清空回收站/批量永久删除仍必须 `file.purge` 票据，Helper 独立校验。
- 剪切/移动任务成功后通过 `file_move_cleanup` 直接清理源路径，不再把源移入回收站；该 RPC 不暴露为 Core 业务 API，仅后台任务执行器调用并写审计。
- 成员盘离线：Core `storage_monitor` 每 5 秒只读扫描；缺失时调用 Helper `storage_auto_unmount`（路径策略 + 挂载源/fstype 校验 + lazy `umount -l` + 审计），标记 `missing` 并在 `storage_alerts` 生成可关闭告警；磁盘恢复后清除告警并允许重新挂载。
- Btrfs 多设备：UUID 映射同时扫描 `/sys/fs/btrfs/<uuid>/devices`，修复非 by-uuid 成员被误判为 `storage.device_busy` 的问题。
- 运行时/依赖：Docker 只读探测统一走 Helper 白名单执行器；移除 podman 遗留依赖；运行自动安装与商店部署接口仍然关闭并返回明确错误码。
- 仍建议后续关注：`IdentityRemove` 无独立票据、WebDAV LOCK 持久化、NFS ACL/客户端默认收紧、审计日志归档后台任务、严格模式部署说明。


---

## 9. Btrfs 在线扩容补充（2026-12-18）

- 新增 `POST /api/v1/storage/pools/{id}/expand`，仅允许 Administrator，必须携带绑定 `storage.btrfs.device_add` + 池 UUID + 新设备稳定标识 + 固定计划 JSON 的一次性票据。
- Core 预检：池必须是 `online` 的 Btrfs 且实际处于挂载状态（陈旧 online 状态会被校正并直接拒绝）、设备必须是 `/dev/disk/by-id/...` 稳定标识、不能是当前/其他池成员、不能是系统/锁定/挂载/已占用设备、不能已有文件系统 UUID。
- Helper 独立复检：挂载点 UUID 与文件系统类型必须是 Btrfs；新设备必须是干净整盘（无分区、无文件系统签名、未挂载、无 holders、非系统盘），命令白名单只允许 `btrfs device add <stable-id> <mount-path>`。
- 成功后任务执行器事务写入 `pool_members` 并刷新 `updated_at`；失败或拒绝不修改成员记录。
- 仍存在的后续项：设备移除、替换与 Balance 尚未开放；在线扩容只接受整块干净空闲盘。


---

## 10. 开机自动挂载补充（2026-12-19）

- Core `storage_monitor::spawn` 启动后先调用 `auto_mount_startup`：读取池列表和 Helper 设备在线情况，仅对 `status == online` 且所有成员盘当前在线的池发起自动挂载；用户主动 `unmounted`、成员缺失、缺失恢复后的池不自动挂载。
- Helper 新增内部 RPC `storage_auto_mount`（无用户票据，仅 Core 启动流程调用）：执行路径策略检查、池 UUID 与稳定设备校验、挂载点占用/已挂载 UUID 与文件系统类型比对；已挂载同 UUID 且类型一致时幂等跳过 `mount`，否则要求空闲挂载点且所有成员归属该 UUID、未锁定后执行 UUID 挂载并写审计。
- Core 记录 `storage.pool.auto_mount` 审计；失败仅记录失败审计并保持/校正为未挂载，不自动重试危险操作；随后周期检测若发现实际未挂载会把陈旧在线状态校正为 `unmounted`。
- 未挂载池的文件相关 API 统一在 Core 前置返回 409（`存储池未挂载`），前端引导前往存储池详情挂载，避免 Helper 泛化路径错误。
- RPC 白名单增至 49 个方法（新增 `storage_auto_mount`）。


---

## 11. 用户资料编辑补充（2026-12-19）

- 设置 → 用户补齐完整编辑入口：用户名、显示名（昵称）、角色权限、禁用状态、新密码（留空不改）、宿主机 UID/GID。
- `PATCH /api/v1/users/{id}` 扩展 `username` 字段并校验用户名格式/唯一性；修改用户名或宿主 UID/GID 属于身份映射变更，要求 `user.update` 票据（`user_identity_digest` 绑定新用户名 + UID + GID）。
- 会话安全：修改密码、角色、禁用状态或用户名后立即吊销该用户现有会话。
- 一致性修复：身份映射同步失败时回滚整个用户记录（包括用户名/UID/GID/角色/密码/显示名/状态），避免接口报错但数据库已改名的半提交状态。
- 前端新增 `updateUser` 与编辑弹窗，表格展示 UID/GID 组合；真实 PAM 票据下已验证改名、新用户名/新密码登录、失败回滚与临时用户删除。


---

## 12. 受保护超级管理员补充（2026-12-19）

- 迁移 `0008_super_admin.sql`：为 `users` 增加 `is_super_admin` 字段与部分唯一索引 `idx_users_single_super_admin`（全局最多一个超级管理员）；已有安装自动把最早启用的管理员提升为超级管理员，若没有启用的管理员则选最早的管理员。
- 首次安装 `POST /api/v1/setup/admin` 创建的管理员固定为超级管理员；公开初始化接口仍只在 `users` 为空时可用。
- 仓储层强制保护：超级管理员不可被降级为其他角色、不可被禁用、不可被删除，返回稳定错误码 `user.super_admin_protected`；普通管理员仍受“至少保留一个启用管理员”保护。超级管理员可修改昵称、密码、用户名等资料。
- 前端用户列表显示“超级管理员 · 受保护”，编辑弹窗禁用角色选择与禁用勾选，删除按钮禁用；后端仍独立校验，不能仅靠界面绕过。
- 已验证迁移后 `admin` 自动成为超级管理员，降级/禁用/删除均返回 409 `user.super_admin_protected` 且账号保持存在。


---

## 13. Linux 统一账号密码补充（2026-12-19）

- 目标：直接使用宿主机 Linux 账号体系作为唯一密码来源，消除 `credentials.map` 与 Core 密码哈希双存储；ovoNAS 用户名映射到已有 Linux UID/GID，不自动 `useradd`。
- 迁移 `0009_linux_auth.sql` 删除 `users.password_hash`；Core 不再依赖 Argon2 或保存任何密码哈希/校验器；配置中的 `[auth.argon2]` 同步移除。
- 登录/共享认证：新增 Helper `user_authenticate`，按 ovoNAS 用户名查身份映射 → 宿主机 UID 对应 Linux 用户名 → PAM `ovonas` 校验；Web/API 登录、WebDAV Basic Auth、FTP/FTPS 全部改走该路径；限流与审计仍由 Core/Helper 分别保留。
- 二次认证：`verify_password` 改为按当前 ovoNAS 用户名解析映射 Linux 账号再走 PAM，与 Web 登录密码完全一致；票据/防重放/限流语义不变。
- 改密：新增 Helper `user_set_password`，由身份映射解析宿主机 Linux 用户名后无参数调用 `chpasswd`，用户名/密码通过 stdin 传入并零化，拒绝换行/NUL；命令白名单新增 `chpasswd`（仅接受空参数）。创建用户/首次安装/修改密码时执行；失败则回滚 Core 用户记录或删除刚创建用户。Samba 密码继续通过 `smb_set_password` 同步。
- 清理：移除上一版内部 `credentials.map` 方案及 `/var/lib/ovonas/credentials.map`、`user_credential_put` RPC；RPC 白名单为 51 个方法（新增 `user_authenticate`、`user_set_password`）。
- 动态验证：将 Core `admin`（映射 UID 1000 的 `debian` Linux 账号）密码设置为 `ovonas-dev` 后，Web 登录与二次认证均走 PAM 成功、错密 401；创建映射 UID 1001 宿主机 `admin` 的临时管理员（密码 `lin-pass-1`），登录与二次认证成功；后台修改密码后 `chpasswd` 更新该 Linux 账号，旧密码登录/二次认证失败、新密码立即成功；临时用户删除，宿主机 `admin` 密码恢复；`credentials.map` 已删除。common/helper/core 全量测试与 clippy 通过。


---

## 14. 用户生命周期同步 Linux 补充（2026-12-19）

- Helper 新增 3 个白名单 RPC（总数 54）：`linux_user_ensure`、`linux_user_sync`、`linux_user_delete`；命令白名单新增 `useradd`、`usermod`、`userdel`、`groupadd`、`groupmod`、`groupdel`，每个命令只接受固定参数模板（用户名白名单字符、UID/GID 1000..60000、禁止 `-r`/shell/任意选项）。
- 创建用户：Core 先 `linux_user_ensure` 创建/复用同名同 UID/GID 的 Linux 用户与主组（若 UID/GID 被其他账号占用则冲突），再写 `identity.map` 和 `chpasswd` 密码；失败按顺序回滚 Linux 账号、身份映射与数据库记录。首次安装未指定 UID/GID 时自动从 ≥10000 分配，不再默认占用宿主机 1000。
- 改名/改 UID/GID：`linux_user_sync` 按当前 UID 找到 Linux 用户，执行 `usermod -l` + 私有组 `groupmod -n`；GID 变更必要时 `groupmod -g` 或 `groupadd` 后 `usermod -g`；UID 变更检查占用后 `usermod -u`；随后同步身份映射，失败回滚数据库并尝试反向同步。改名要求映射的 Linux 用户名与 ovoNAS 旧用户名一致（或已等于新用户名），旧映射不一致时明确拒绝而非误改其他宿主机账号。
- 删除用户：票据消费后先校验超级/最后管理员保护，再调用 `linux_user_delete` 删除同名 Linux 用户及私有主组（`userdel` 不带 `-r`，保留文件），最后删除 Core 记录与身份映射。
- 边界：UID/GID 变更不自动递归 `chown` 既有文件；ovoNAS 共享 ACL 用户组仍是逻辑组，尚未同步 Linux 附加组；宿主机已有映射但用户名不一致的旧账号不会自动改名，改名前需把映射调整到同名 Linux 账号。
- 创建自动分配：`GET /users/next-host-ids` 调用 Helper `linux_user_next_ids` 从 ≥10000 遍历宿主机 NSS 找同时空闲的 UID=GID，Core 再排除数据库现有映射；前端新建用户弹窗自动填充两个只读字段并在提交时用该值计算 `user.create` 票据摘要，用户不再手工填写。
- 动态验证：创建 `ovosync`(UID/GID 10250) → 宿主机出现同名 Linux 用户/组，PAM 登录与二次认证成功；改名 `ovosync2` 后宿主用户名/组名同步、旧名登录失败新名成功；改 UID/GID 10251 后 `/etc/passwd` 与主组同步且登录成功；删除后宿主用户与组均不存在。


---

## 15. 销毁已挂载存储池校验修复（2026-12-19）

- 现象：管理员（含普通管理员）对已挂载池执行合并删除时，重新认证成功但任务报 `storage.device_busy`：`/dev/vdc 挂载于 /mnt/hdd`；实际计划第一步就是 `umount`。
- 原因：Helper `destroy_pool` 的 verify 对每个成员调用通用 `ensure_destructive_target`（禁止任何挂载），未豁免该池自身挂载点。
- 修复：新增 `ensure_destructive_target_for_unmount(scan, host, device, allowed_mount_path)`；仅允许成员设备挂载在**当前池自己的 mount_path**（此前已校验该挂载点 UUID 与池记录一致），其他挂载路径仍拒绝；销毁计划仍先执行 `umount` 再 `wipefs`，缺失成员继续跳过。
- 测试：新增“销毁已挂载池成功”和“成员挂载在其他路径仍拒绝”两个 Helper 集成测试，全部通过；已部署 Helper。


---

## 16. 安全审查报告整改（2026-12-19）

已修复：

1. **二次认证任意 PAM 用户爆破**：Core `/auth/reauth` 忽略请求体 `admin_user`，强制使用当前会话用户名；Helper `verify_password` 未找到身份映射直接 fail-closed（不再拿任意字符串调 PAM），限流键统一 trim 归一化；Core 登录/FTP/WebDAV 对不存在用户也触发占位 PAM 校验以降低枚举时序差异。
2. **首次初始化抢注**：Helper 启动生成 root `0600` `/var/lib/ovonas/setup-token`，新增 `setup_token_verify` RPC（常量时间比较），`POST /setup/admin` 必须携带有效令牌（缺失/错误 `auth.setup_token_invalid`）；SetupPage 增加令牌输入；首次安装 UID/GID 留空自动分配。
3. **挂载点/池根符号链接**：新增 Helper `paths` 模块，从 `/` 逐级 `openat(O_NOFOLLOW|O_DIRECTORY)` 打开/创建目录；`open_root` 使用该实现；`fchown/fchmod` 改为 dirfd 上操作，杜绝 symlink 跟随到 `/etc`。
4. **NFS**：必须显式客户端列表，拒绝 `*` 通配符；NFS 共享若设置 allowed_users/groups 直接拒绝（AUTH_SYS 不能按用户组过滤）；核心与 Helper 双侧校验。
5. **回收站元数据**：`O_NONBLOCK|O_NOFOLLOW` 打开，`fstat` 仅普通文件，8 KiB 上限；`trash_restore` 先进入目标身份再读取元数据。
6. **附加组权限**：Helper `CredentialGuard` 只使用 NSS `getgrouplist` 计算出的宿主附加组，不再合并 Core 传入的 ovoNAS 组 GID。
7. **WebDAV/FTP 明文边界**：默认绑定改为 `127.0.0.1`；配置示例同步；TLS/非回环仍需部署时显式开启证书（残余：未强制拒绝显式非回环明文配置）。
8. **SMB 空授权**：Helper 对空 valid users 且未允许 guest 的共享输出 `valid users = __ovonas_no_access__` / `invalid users = *`，允许 guest 时 `guest only = yes`；前端对空授权且未勾选 guest 的 SMB 共享阻止提交。
9. **PAM 栈**：`deploy/pam.d/ovonas` 改为显式最小 `auth required pam_unix.so` / `account required pam_unix.so`，不再 `@include common-auth`，避免联动宿主 faillock/MFA/SSO。
10. **分区破坏目标**：`ensure_destructive_target` 对分区目标补查父盘只读/holders、同盘整盘/其他分区挂载及其他分区 holders；整盘与分区均先按挂载源解析，无法解析的块设备挂载源 fail-closed。
11. **空设备列表 UUID 校验**：空 devices 直接拒绝；要求每个所选设备都存在且 UUID 匹配。
12. **文件任务权限**：`create_file_task` 同时要求 `FileRead` + `FileWrite`；runner 核对 `task.owner == payload.user_id`。
13. **任务载荷泄漏**：`/tasks` 列表非管理员按 owner 过滤；`/tasks/{id}` 与 `/tasks/{id}/events` 非管理员仅可访问自己的任务。
14. **文件会话**：分块/关闭/abort 参数新增 `user_id` 并核对会话所有者；按用户 16 会话上限 + 全局 64；会话表值改为 `Arc<Mutex<...>>`，I/O（write/read/fsync/rename）不再持全局表锁。
15. **设置本地回退**：新增 `web.allow_local_settings_fallback`（默认 false，仅测试/开发显式开启），生产 Helper 不可用时不再本地写 config。
16. **用户接管**：`linux_user_ensure` 拒绝已有同名 Linux 用户及已有 GID，禁止通过创建 ovoNAS 用户接管宿主账号/复用已有组。
17. **安装/前端**：`install.sh` 安装 Web 前拒绝符号链接并清理旧目录；Samba include 检测只匹配非注释行；`--dry-run` 不再修改 smb.conf。Web 增加 CSP/nosniff/X-Frame-Options/Referrer-Policy/Permissions-Policy，主题脚本外置；Store 外链仅允许 http/https；WebDAV 属性 SQL LIKE 转义 `%`/`_`/`\`；CLI 会话文件 `O_NOFOLLOW` 读取与原子替换；Helper identity.map 临时文件创建即 0600。

残余（后续建议）：Core 管理面内置 TLS/反代强制策略；审计 JSONL 独立只追加通道；票据消费表持久化跨 Helper 重启；`tools/dev-ui.sh` 临时目录与弱口令；批量永久删除原子性。

验证：`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`、前端 typecheck/build 全部通过；KVM 部署后验证普通登录/二次认证、忽略 `admin_user=root` 提权尝试并返回 401、CSP/安全响应头生效、setup token 文件 root 0600 创建、共享配置正常重载。


---

## 17. 残余项完全收敛（2026-12-20）

- **管理面与共享 TLS**：Core 内置 TLS 监听（`server.tls` 证书/私钥，`tls.rs`）；`Config::validate` 拒绝任何非回环 `server.bind`、`shares.webdav_bind`、`shares.ftp_bind` 在 `tls.enabled=false` 时启动；TLS 启用时校验证书/私钥存在并可解析。KVM 实测生成自签证书后 Core 管理面 HTTPS 8443、WebDAV HTTPS 8080、FTP FTPS 2121 全部启用，明文 HTTP 连接失败。
- **审计只追加**：`/var/log/ovonas/audit.log` 改为 `0620 root:nas` + `chattr +a`（安装脚本写入并设置标志）；Core `AuditLog::clear` 只删除 SQLite 可查询表，不再截断/重写 JSONL。KVM 已验证 `lsattr` 为 `-----a--------e-------`，登录/二次认证写入正常，审计日志无写入错误。
- **票据消费持久化**：`TicketSigner` 将已消费 nonce+过期时间持久化到 `helper-ticket.consumed`（root 0600，O_NOFOLLOW，严格一批），启动过滤过期并压缩；写入使用 append+sync_data，持久化失败拒绝票据。新增单测验证重建 signer 后旧票据仍返回 `Consumed`；VM 已生成 `helper-ticket.consumed` 并记录 newly consumed nonce。
- **批量永久删除**：新增 `validate_purge_batch` 在 Helper 消费票据前检查路径、父子重叠、租约、存在性；`purge_batch` 先全部 `renameat_with(NOREPLACE)` 到同目录隐藏暂存名（任一失败逆序回滚原名），全部成功后再递归删除，避免部分原路径已删除的半成品状态；同时 `remove_live_path` 将 CredentialGuard 提前到打开父目录之前。
- **dev-ui**：随机 `mktemp -d` 0700 临时目录（退出默认清理，`OVONAS_KEEP_DEV_DIR=1` 保留），随机 24 hex 开发密码并打印，不再固定 `/tmp/ovonas-dev` 与 `ovonas-dev` 弱口令。
- **CLI/映射**：会话文件 `O_NOFOLLOW` 读取 + 创建即 0600 的临时文件原子 rename；identity.map 临时文件创建即 0600。
- **部署脚本**：Web 安装前拒绝符号链接并清理旧目录；PAM 最小栈；smb.conf 检测忽略注释行，dry-run 不改文件；审计文件权限 0620+append-only。
- 前端/文档：README、架构、部署说明、配置示例同步；CSP 主题脚本外置；Store 外链限定 http/https。

验证：`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`、前端 typecheck/build 通过；KVM 重新部署后 HTTPS 登录/二次认证、CSP/安全头、WebDAV/FTPS TLS、审计 append-only、setup token、票据消费状态文件均验证通过。


---

## 18. 用户态 Podman 容器管理安全边界（2026-12-20）

- 全面移除 Docker 运行时探测/依赖；Helper 只执行固定模板 `podman`（version/info/ps/images/logs/start/stop/restart/rm/rmi）与 `podman-compose --version`，不提供 exec、任意参数、privileged 或运行时 socket。
- 每个 ovoNAS 用户以映射的 Linux UID/GID 运行 rootless Podman（`setpriv --init-groups`）；存储与运行时目录按 UID 隔离在 root 所有的根目录下（每用户 0700）；不使用 `nas` 用户运行容器（避免访问 Helper 0600 socket/数据库）。
- 首次访问时为该用户补齐 `/etc/subuid`、`/etc/subgid` 的 65536 区间：保留已有条目、检测重叠、原子写入、拒绝符号链接；用户态存储目录拒绝符号链接/非目录。
- 变更操作（容器启停重启删除、镜像删除）接入一次性票据：`OperationKind` 扩展 `container.start/stop/restart/remove`、`image.remove`，摘要绑定动作与完整 64 位对象 ID；Helper 在消费票据前独立枚举当前用户态对象、要求容器 `ovonas.managed=true` 且状态匹配，再消费票据执行。Core 侧动作超时 75 秒覆盖 10 秒优雅停止。
- 删除用户前清理该用户的用户态容器并删除 `/var/lib/ovonas-runtime/<uid>`、`/run/ovonas-runtime/<uid>`，防止 UID 复用后继承旧容器；存储池文件仍保留。
- Helper systemd unit：因 rootless 需要 setuid `newuidmap/newgidmap`，`NoNewPrivileges=no`；`SystemCallFilter=@system-service @mount seccomp sethostname setdomainname`；保持 `PrivateTmp=no`/共享 mount namespace 与地址族限制。已动态验证 rootless Podman 4.3.1 状态/容器/镜像/启用停止重启删除/日志与票据流程，以及非托管容器拒绝操作。
- 前端容器管理页（`#/containers`，兼容旧 `#/docker`）展示当前用户态运行时、容器/镜像；变更全部经二次认证弹窗与自动附加票据；外部容器只读展示。

## 19. Podman 用户态完整管理功能安全边界（2026-12-20）

- 扩展 RPC 白名单至 72 个：新增 `runtime_container_create`、`runtime_image_pull`、`runtime_compose_list/action`、`runtime_network_list/action`、`runtime_preferences_get/set_mirrors/set_proxy/set_service/set_storage`、`runtime_autostart`。
- 票据类型扩展 `container.create`、`image.pull`、`compose.manage`、`network.manage`、`runtime.settings`；Core 按请求内容重建绑定动作/目标的摘要，Helper 独立复核票据字段并在执行前再次校验容器/镜像/项目/网络与状态。
- Podman 参数校验：`podman run` 仅接受固定 `-d`、`--name`、固定标签（`ovonas.managed=true`/`ovonas.autostart=true`）、`--restart`、`-p`（宿主端口≥1024，tcp/udp）、`-e`、`-v`（禁止系统/控制面路径与 docker/podman socket）、受控镜像引用与命令参数；`pull`/`network`/`stop --all` 等同样严格模板；`podman-compose` 仅允许 `--version` 与 `-p <项目> -f compose.yaml (up -d|start|stop|restart|down)`。
- Compose 目录固定在 `<state_dir>/<uid>/compose/<project>/`，项目名严格校验，原子写入 rootless 用户文件；删除项目先确认项目容器，再执行 down 并清理目录；服务停用后禁止 up/start/restart。
- 偏好设置：`<state_dir>/prefs/<uid>.json` root 0600 保存代理密码/加速源/开关；API 只返回 `has_password`，代理密码不写日志/审计；加速源写入用户态 `registries.conf`；代理通过进程级环境变量注入；设置变更需 `runtime.settings` 票据。
- 镜像仓库搜索仅请求固定公共域名：`hub.docker.com`（Docker Hub）与 `1ms.run/api/v1/registry/search`（当加速源包含 1ms 或 Docker Hub 不可达时回退），不接受用户传入域名；无网络时返回 `502 runtime.registry_unavailable`；镜像拉取仍由 rootless Podman 执行。
- 管理范围调整为当前用户的 rootless 命名空间内所有容器，符合“用户态权限 = 当前映射用户权限”的边界；跨用户、root 命名空间与 Core/Helper 控制面不可达。


## 20. 运行时存储位置切换安全边界（2026-12-20 补充）

- `PUT /runtime/preferences/storage` 使用 `runtime.settings` 票据，摘要计划 `{ "action": "storage", "pool_id": <UUID|null> }` 绑定目标存储池；Core 只接受数据库中存在且状态为 online 的存储池，解析挂载点后交给 Helper。
- Helper 独立校验挂载路径（绝对、无 `..`、无空白/控制字符/引号、非系统保留路径）并确认是真实挂载点；在池内创建 root 所有 0711 的 `.ovonas/runtime` 与目标 UID 0700 目录；必要时仅给池根目录补其他用户执行位，不授予读/写/列目录。
- 写入用户态 `storage.conf` 经 `O_NOFOLLOW`/普通文件校验与原子替换；偏好 JSON 仍为 root 0600。切换前停止并等待当前用户容器完全停止；迁移通过新增白名单固定模板 `cp -a -- <绝对源> <绝对目标>`，以目标映射用户身份运行（setpriv），不能读写系统保留路径；目标非空拒绝覆盖，失败清理部分目标。
- 系统默认位置与自定义位置之间切换会迁移容器/镜像数据并清理旧副本；用户态存储不可用时偏好接口仍可切换回默认，运行时状态返回明确错误。删除用户时清理偏好及挂载有效时其自定义存储目录。

- 文件管理隔离：池根 `.ovonas`（运行时存储内部目录）与 `.ovonas-trash`/`lost+found` 一样从目录列表隐藏；路径解析在首组件即拒绝 `.ovonas`（`file.forbidden`），新建/重命名/上传/删除/回收站恢复均无法进入或覆盖该目录。

- 上传临时文件隔离：`.ovonas-upload-*` 与批量永久删除暂存 `.ovonas-purge-*` 在目录列表中隐藏，路径解析与新建名称均拒绝这些内部保留前缀；Helper 重启导致会话丢失时残留的临时文件不再暴露给文件管理/WebDAV/FTP。


---

## 21. 2026-12-21 安全审计整改

1. **Compose Remove 符号链接删除**：Helper 不再对用户目录派生的 Compose 项目路径调用 `std::fs::remove_dir_all`；新增基于受信目录 fd 的 `remove_runtime_relative` / 递归 `openat(O_NOFOLLOW|O_DIRECTORY)` 删除，逐级拒绝符号链接（中间或末级），子项符号链接只删除链接本身。测试覆盖 `home/compose -> /` 与项目目录符号链接，确认外部目录不受影响。
2. **运行时存储迁移旧目录清理**：`update_storage` 的系统默认位置与池内目标/旧位置清理、失败回滚与 `remove_user_state` 均改为相同的 fd 相对无符号链接删除；不再以 root `remove_dir_all` 跟随用户控制的中间链接。
3. **移动任务永久删除绕过票据**：移除 `file_move_cleanup` RPC 及白名单方法（RPC 白名单 71 个）；后台 `move` 任务复制成功后通过常规 `file_trash` 将源路径移入回收站，永久删除仍需 `file.purge` 二次认证票据。
4. **登录失败限流淘汰绕过**：限流表只对存在的 ovoNAS 账号记录失败（不存在用户名仍执行等价 PAM 校验与审计，但不写入/挤占按账号计数）；超过清理阈值时只清理锁定已过期或超过锁定窗口的条目，绝不淘汰仍在累计失败的真实账号；增加 3000 个随机用户名洪泛回归测试，确认目标账号仍按时锁定。
5. **FIFO 阻塞与下载流空转**：`read_open` 先用 `fstatat(AT_SYMLINK_NOFOLLOW)` 确认普通文件，再以 `O_NONBLOCK|O_NOFOLLOW` 打开并用 `fstat` 校验类型与 `dev/ino`；新增 FIFO 拒绝测试。Core 下载流在 `chunk.eof` 或空分块且未达声明大小时关闭 Helper 读会话并返回错误，不再同一 offset 空转。

验证：`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace` 通过；新增/更新 Compose/存储符号链接清理、FIFO 打开、登录限流洪泛、RPC 方法数量测试。

---

## 22. 2026-12-26 Helper 清理与凭据边界加固

根据第二轮 Helper 隔离审查继续加固：

1. **递归清理拒绝嵌套挂载点**：`runtime.rs` 与 `files.rs` 的递归删除在进入目录项前比较 `st_dev` 与 `statx(STATX_MNT_ID)` 挂载 ID；遇到 rbind/FUSE 等挂载点立即拒绝，不再先删除挂载源内容再在 `rmdir` 时才报 EBUSY。
2. **旧存储清理校验池挂载**：`update_storage` 迁移成功后仅当旧池根仍是当前挂载点才清理旧容器存储目录（默认目录不受影响）；`remove_runtime_relative` 与 `remove_storage_path_no_follow` 逐级检查不跨越挂载点，并用 `paths::open_dir_nofollow_optional` 防止 base 中间组件符号链接；`ensure_storage_pool_root` 同样从 `/` 逐级校验。
3. **文件操作凭据顺序一致**：`read_open`、`write_open`、`rename`、`trash` 在打开根路径前切换到目标 fsuid/fsgid/附加组，避免 root 解析中间目录绕过 0700 权限边界；`trash` 准备回收站目录时再临时恢复 root，之后重新切换。
4. **损坏偏好不阻塞用户删除**：`remove_user_state` 读取偏好文件失败时告警并跳过池内清理，继续清理本地 state/run 目录与常规偏好文件，避免损坏文件导致删除用户永久失败。
5. **上传临时文件不泄漏**：`write_open` 在会话配额检查失败时删除已创建的 `.ovonas-upload-*` 临时文件；增加 16 个会话上限回归测试。
6. **迁移等待更保守**：`update_storage` 等待容器停止阶段遇到 `podman ps` 失败继续重试，超时后中止迁移并报错，不再把列表失败当作“全部已停止”继续复制。
7. **批量永久删除回滚不覆盖**：`purge_batch` 暂存回滚使用 `RENAME_NOREPLACE`，若原路径在窗口期出现新文件则保留新文件并记录告警。
8. **符号链接错误码**：`files.rs::map_io` 将 `ELOOP` 映射为 `file.path_invalid`。

验证：`cargo test -p ovonas-helper`（85+9+22 测试通过）、`cargo clippy -p ovonas-helper --all-targets -- -D warnings` 通过；新增 `mount_id_matches_for_fd_and_child_entry`、`remove_user_state_survives_corrupt_prefs_and_cleans_local_dirs`、`write_open_limit_does_not_leak_temporary_file`。
