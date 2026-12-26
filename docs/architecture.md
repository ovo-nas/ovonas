# ovoNAS 架构总览（Demo 版）

> 更新：2026-12-18。本文描述**当前代码实际实现**；历史论证见 [`架构骨架审查.md`](架构骨架审查.md) 与 [`adr/README.md`](adr/README.md)。

## 1. 设计目标

ovoNAS 是 Linux 上的非侵入式 NAS 管理平面：

1. **Core 非特权**：以 `nas` 用户运行，只处理 HTTP/API、会话、任务编排与业务状态，不执行特权命令、不直接读写用户数据。
2. **Helper 唯一特权执行点**：以 root 运行，只接受结构化白名单 RPC；命令参数固定白名单，禁止任意 Shell。
3. **危险操作三重门**：计划校验 → 二次认证票据 → Helper 独立复检并执行；全程审计。
4. **数据安全优先**：不隐式销毁/转换数据；删除进入回收站；永久删除/清空回收站必须 `file.purge` 票据。
5. **长任务后台化**：Task Manager 持久化队列、并发 worker、目标互斥、SSE 进度；页面刷新可恢复任务提示。
6. **统一 API**：Web UI 与 CLI 共用 `/api/v1`，同一套认证、RBAC、审计与错误模型。

## 2. 运行拓扑

```text
┌──────────────┐    HTTP/JSON + Cookie/CSRF    ┌─────────────────────────────┐
│ Browser UI   │──────────────────────────────▶│ ovonas-core (user: nas)     │
│ React/Vite   │◀──────────────────────────────│ - /api/v1 + SPA 静态托管     │
└──────────────┘        SSE task progress      │ - session / RBAC / reauth    │
┌──────────────┐                               │ - TaskManager + worker       │
│ ovocli       │──────────────────────────────▶│ - StorageMonitor             │
└──────────────┘                               │ - FileAccess / Shares / Audit│
                                               │ - 内置 WebDAV / FTP 服务     │
                                               └──────────────┬──────────────┘
                                                              │ Unix socket 0600
                                                              │ SO_PEERCRED + framed RPC
                                                              ▼
                                               ┌─────────────────────────────┐
                                               │ ovonas-helper (root)        │
                                               │ - 77 个白名单 RPC            │
                                               │ - 存储安全复检/白名单命令    │
                                               │ - 文件 openat 访问           │
                                               │ - SMB/NFS 配置重载           │
                                               │ - PAM 校验 + HMAC 票据       │
                                               │ - 审计日志 (JSONL/SQLite)    │
                                               └─────────────────────────────┘
```

部署单元：`ovonas-helper.socket`（socket activation）、`ovonas-helper.service`（root）、`ovonas-core.service`（nas）。Helper 必须共享宿主机 mount namespace，因此 unit 中不使用 `PrivateTmp` / `PrivateMounts` / `ProtectSystem=strict` / `ReadWritePaths=`。

## 3. 多仓库与依赖规则

| 仓库 | 依赖 | 约束 |
|---|---|---|
| `ovonas-common` | 无业务 crate | 共享类型、RPC 契约、摘要算法、权限矩阵 |
| `ovonas-rpc` | common | Core ↔ Helper Unix socket 传输、帧、`SO_PEERCRED`、PAM 代理、票据签名/校验 |
| `ovonas-pam` | common+rpc 契约 | PAM `ovonas` service；只返回认证结果 |
| `ovonas-storage` | common | 纯逻辑：设备发现、UUID/sysfs、挂载解析、计划构造；无副作用、无 `unsafe` |
| `ovonas-helper` | common+rpc+pam+storage | root 执行器，不依赖 Core |
| `ovonas-core` | common+rpc+pam?+storage | 非特权业务服务，不执行特权命令 |
| `ovonas-cli` | common + HTTP | 只通过 Core API |

跨仓库改动顺序：被依赖仓库先提交并推 tag → 依赖方更新 → 超项目更新 submodule 指针。

## 4. Core 结构

### 4.1 模块

- `api/`：Axum handlers / DTO / OpenAPI；`auth` 中间件、CSRF、问题响应。
- `session/`：内存会话（绝对 8h / 空闲 30min）、Cookie/CSRF、登录限流、首次安装引导；登录密码由 Helper PAM 校验映射的 Linux 账号。
- `tasks/`：SQLite 任务状态机、目标互斥、并发 worker、`StorageTaskRunner`（存储动作 + 文件复制/移动）。
- `storage/`：`pools`/`pool_members` 仓储、计划编排、池任务载荷。
- `storage_monitor/`：Core 启动时先对上次为 `online` 且成员盘齐全的池调用 Helper `StorageAutoMount` 自动挂载（成员缺失/用户主动卸载的不自动挂）；随后每 5 秒只读探测设备，成员盘缺失自动调用 Helper `StorageAutoUnmount`，更新池状态与告警表，并在实际未挂载时校正陈旧状态。
- `file_access.rs`：统一文件 RPC 客户端（Core 只流过数据/分块）。
- `shares.rs`、`smb.rs`、`nfs.rs`、`webdav.rs`、`ftp.rs`：共享配置与内置协议服务。
- `audit.rs`：Core SQLite + JSONL 双写；JSONL 文件 `0620 root:nas` + `chattr +a` 只追加，清空操作只删除可查询 SQLite 表、不截断文件。
- `settings.rs`：白名单配置校验与写回（生产由 Helper 落盘）。
- `identity_sync.rs`：启动时强制对账用户 ↔ 宿主机 UID/GID 映射；通过 Helper `chpasswd` 同步 Linux 密码。
- `catalog.rs`：本地 Compose Catalog 读取与结构化 YAML 风险扫描。
- `db.rs`：SQLite 打开、迁移、升级前 `VACUUM INTO` 备份。

### 4.2 主要路由（`/api/v1`）

| 分组 | 路由 |
|---|---|
| 认证 | `POST /auth/login`、`POST /auth/logout`、`GET /auth/session`、`POST /auth/reauth` |
| 首次引导 | `GET /setup/status`、`POST /setup/admin` |
| 系统 | `GET /health`、`/system/info`、`/system/metrics`、`/network`、`/services`、`/dependencies` |
| 用户/组 | `/users`、`/users/next-host-ids`、`/users/{id}`、`/groups`、`/groups/{id}/members/{user_id}` |
| 存储 | `/storage/devices`、`/storage/devices/{id}/wipe`、`/partition`、`/storage/pools`、`/pools/plan`、`/pools/import`、`/pools/{id}`、`/mount`、`/unmount`、`/scrub`、`/expand`（Btrfs 在线扩容）、`/destroy` |
| 告警 | `GET /storage/alerts`、`POST /storage/alerts/{id}/dismiss` |
| 文件 | `/storage/pools/{id}/files`（GET/PUT/DELETE）、`/files/content`、`/tasks`、`/files/rename`、`/files/purge`、`/dirs`、`/storage/files/purge`（批量） |
| 回收站 | `GET /storage/pools/{id}/trash`、`POST /pools/{id}/trash/restore`、`DELETE /pools/{id}/trash` |
| 共享 | `/shares`、`/shares/{id}` |
| 任务 | `GET /tasks`、`/tasks/{id}`、`/tasks/{id}/events`（SSE）、`POST /tasks/{id}/cancel` |
| 审计 | `GET /audit`、`/audit/events`（limit/offset/outcome/module，返回 total）、`POST /audit/clear`、`GET/PUT /audit/archive/policy`、`GET /audit/archive/archives`、`POST /audit/archive/run` |
| 应用/运行时 | `/apps`、`/apps/{id}`、`/apps/{id}/{install,update,uninstall}`（任务 + 票据）；`/runtime`（当前用户的 rootless Podman）、`/runtime/containers`、`/runtime/containers/{id}/logs`、`/runtime/containers/{id}/{start,stop,restart,remove}`、`/runtime/images`、`/runtime/images/{id}/remove`、`/runtime/install`（返回未支持） |
| 设置 | `/settings` |

### 4.3 认证与一次票据

- 管理面：`[server] bind` 非回环监听必须启用 `[server.tls]`（证书/私钥存在且可解析），否则配置校验拒绝启动；TLS 同时用于内置 WebDAV/FTPS。回环可保持 HTTP + 本地/反向代理 HTTPS。
- 登录：Core 查找 ovoNAS 用户名 → Helper `user_authenticate` 解析映射的宿主机 Linux 用户名 → PAM 校验密码；不存在/未映射用户也执行占位 PAM 校验以降低时序枚举；失败按用户限流；会话 Cookie `HttpOnly Secure SameSite=Lax`；CSRF token 只存内存。
- 票据持久化：Helper `helper-ticket.consumed`（root 0600）记录非本 helper-ticket.key 的已消费 nonce 及过期时间，重放防护跨 Helper 重启；启动时清理过期 nonce。
- 二次认证：前端 `POST /auth/reauth` 只提交密码；Core 始终使用当前会话用户名（忽略请求体 `admin_user`）转发 `VerifyPassword`；Helper 只对已映射到宿主 Linux 账号的 Core 用户做 PAM `ovonas` 校验（未映射 fail-closed），限流键使用归一化用户名。
- 统一 Linux 密码：Web/API 登录、WebDAV、FTP 与二次认证共享同一个映射 Linux 账号密码（PAM）；创建用户和修改密码通过 Helper `user_set_password` 执行 `chpasswd` 更新该 Linux 账号，并继续同步 Samba 密码；Core 用户表不保存密码哈希（迁移 0009 删除 `password_hash`）。
- 票据内容：`op + target + operation_digest + nonce + expires_at`，TTL≈120s；摘要由规范化 JSON + SHA-256 计算（`operation_digest`）。
- 票据消费：Core 调用 Helper；Helper `verify_and_consume` 原子校验并消费；到期/重放/目标不符均拒绝并审计。
- 新增操作：`audit.clear` 也已接入票据链（Core 通过 `ConsumeTicket` 消耗，动作 `audit.clear`）。
- 角色矩阵：Administrator / Operator / User / ReadOnly；`StorageDestructive` 仅 Administrator；`ConfigEdit` 仅 Administrator；Operator 可挂载/共享/应用管理（scoped 用户管理）。
- 用户管理：`PATCH /users/{id}` 支持修改用户名、显示名、密码、角色、禁用状态与宿主机 UID/GID；用户名/UID/GID 变更属于身份映射变更，必须携带 `user.update` 票据，并通过 `linux_user_sync` 同步 Linux 账号（改名、UID/GID），再同步 Helper 身份映射；密码通过 Helper `chpasswd` 同步修改 Linux 账号；任一同步失败回滚用户记录/宿主改动。密码/角色/禁用/用户名变更会吊销该用户现有会话。Core 用户表不保存密码哈希。
- Linux 用户生命周期：`GET /users/next-host-ids` 通过 Helper `linux_user_next_ids` 查询宿主机与数据库都空闲的下一个 UID/GID（两者相同，≥10000），前端创建弹窗自动填入只读展示，重新认证票据绑定该 UID/GID；`POST /users` / 首次安装先 `linux_user_ensure` 创建同名 Linux 用户和主组（已有同名 Linux 用户或 UID/GID 被占用则冲突拒绝，不接管已有账号），再写身份映射与密码；`DELETE /users/{id}` 票据校验和删除预检通过后先 `linux_user_delete` 删除 Linux 用户及私有主组（保留文件），再删除数据库记录；首次安装未指定 UID/GID 自动从 ≥10000 分配。共享 ACL 的 ovoNAS 用户组仍为逻辑组，未同步到 Linux 附加组。
- 首次安装令牌：`POST /setup/admin` 在 users 表为空时仍必须携带 Helper 校验的 root `0600` `/var/lib/ovonas/setup-token`；缺少/错误返回 `auth.setup_token_invalid`，防止未初始化实例被匿名抢注。
- 超级管理员：`setup/admin` 创建的首个管理员标记 `is_super_admin=1`（迁移 0008 为已有安装提升最早启用的管理员，部分唯一索引保证最多一个）。`users::update` 禁止降级或禁用，`users::delete` 禁止删除，返回 `user.super_admin_protected`；仍可修改昵称、密码、用户名等资料。

### 4.4 任务状态机

```text
queued ──▶ running ──▶ succeeded
   │          │ ─────▶ failed
   │          │ ─────▶ cancelled
   └─cancel──▶ cancelled
   worker 重启：running ──▶ interrupted
```

- SQLite 任务表 + `idx_tasks_active_target` 部分唯一索引保证同目标互斥。
- `TaskManager` 支持并发 worker；任务终态写 result/error 与审计；服务启动把残留 running 标记 `interrupted` 不自动重试。
- 长任务 RPC 使用 `call_with_timeout`（整盘写零 24h）。
- 任务类型：存储创建/导入/挂载/卸载/Scrub/销毁/擦除/分区、`file.copy`、`file.move`。
- 文件移动：先复制到目标（可跨池），成功后源路径移入回收站（可恢复，永久删除仍必须走 `file.purge` 票据）；复制/移动均可撤销（逆任务或删除目标）。
- 前端 `TaskTipsProvider` 轮询 `/tasks?status=running|queued`，刷新后自动恢复未结束任务提示；完成显示 2 秒读条并自动隐藏。

## 5. Helper 与 RPC

### 5.1 传输与安全

- Unix socket `0600`，`SO_PEERCRED` 强制对端 uid == `helper.core_uid`（0 表示未初始化 → fail-closed）。
- 帧格式：4 字节大端长度 + JSON；最大 1 MiB；未知方法拒绝并审计。
- 启动时加载/生成票据 HMAC key（0600）；Core 无法读取。
- Helper 独立性：不依赖 Core，所有目标路径、设备、挂载与文件身份由 Helper 独立计算/校验。

### 5.2 RPC 白名单（77 个）

- 网络配置：`network_configure`（绑定完整配置摘要的 `network.manage` 票据，Helper 重新校验并快照受管文件）、`network_confirm`、`network_rollback`。`GET /api/v1/network` 返回接口状态/速率/双工/MTU、IPv4/IPv6 地址、全部网关、DNS 加密状态与可编辑配置；`PUT /api/v1/network/config` 写入 `00-ovonas-<iface>.network`、`50-ovonas.conf`、`90-ovonas-network-performance.conf` 与 `/etc/ovonas/network.json`，120 秒内未确认自动恢复快照并重载 networkd/resolved/sysctl。DoH 模式由 Helper 将 resolved 上游指向 `127.0.0.1:5353`，Core 轮询配置热启停固定提供方（Cloudflare/Google/Quad9）的 HTTPS DNS 代理。


| 类别 | 方法 |
|---|---|
| 基础 | `ping`、`get_system_info`、`get_system_metrics`、`get_network_info`、`get_service_status`、`check_dependencies` |
| 认证/票据 | `verify_password`、`consume_ticket` |
| 身份/认证 | `identity_put`、`identity_remove`、`identity_list`、`user_authenticate`、`user_set_password`、`linux_user_ensure`、`linux_user_sync`、`linux_user_delete`、`linux_user_next_ids`、`setup_token_verify` |
| 共享/配置 | `smb_apply`、`nfs_apply`、`smb_set_password`、`config_patch` |
| 运行时 | `get_runtime_status`、`runtime_list_containers`、`runtime_container_create`、`runtime_container_logs`、`runtime_container_action`、`runtime_list_images`、`runtime_image_pull`、`runtime_image_remove`、`runtime_compose_list`、`runtime_compose_action`、`runtime_network_list`、`runtime_network_action`、`runtime_preferences_get`、`runtime_preferences_set_mirrors`、`runtime_preferences_set_proxy`、`runtime_preferences_set_service`、`runtime_preferences_set_storage`、`runtime_autostart` |
| 存储 | `storage_list_devices`、`storage_create_pool`、`storage_import_pool`、`storage_mount`、`storage_unmount`、`storage_auto_unmount`、`storage_auto_mount`、`storage_scrub`、`storage_btrfs_device_add`、`storage_destroy_pool`、`storage_wipe_device`、`storage_disk_partition` |
| 文件 | `file_list`、`file_stat`、`file_mkdir`、`file_delete`、`file_trash`、`file_trash_list`、`file_trash_restore`、`file_trash_purge`、`file_trash_empty`、`file_purge`、`file_purge_batch`、`file_rename` |
| 文件会话 | `file_write_open/chunk/close/abort`、`file_read_open/chunk/close` |

### 5.3 文件安全模型

- 路径先按组件规范化：拒绝绝对路径、`..`、`.`、NUL、空组件、任何 `.ovonas-trash` 组件。
- 以 `openat`/`fstatat`/`renameat`/`renameat_with(NOREPLACE)`/`unlinkat` 与 `O_NOFOLLOW` 从挂载点逐级打开，符号链接不跟随。
- `CredentialGuard`：在专用线程/阻塞任务中切换 `fsuid/fsgid/groups`、清空有效 capabilities，Drop 时恢复，防止凭据泄露到线程池。
- 写文件：同目录临时文件 + 分块写入 + 原子重命名；上传租约阻止父目录被删除/重命名/移动。
- 回收站布局：`.ovonas-trash/<uid>/<timestamp>-<uuid>-<name>`，元数据在 `.ovonas-trash/<uid>/.ovonas-meta/<trash_name>.json`；根目录 root:root `0711`，用户目录 `0700`；根列表与直接路径访问均屏蔽 `.ovonas-trash`。
- 永久删除/清空回收站/批量删除必须 `file.purge` 票据；普通删除无票据直接回收站；`file_trash_restore` 不覆盖已有目标；恢复后删除元数据。
- 文件移动成功后源路径进入回收站；永久删除仅能通过 `file.purge` 票据调用 `file_purge`/`file_purge_batch`。

### 5.5 用户态 Podman 容器管理

- **运行身份**：Core 把当前登录用户 `user_id` 传给 Helper；Helper 从 `identity.map` 解析宿主机 UID/GID/NSS 用户名，以 `CommandContext` + 固定路径 `/usr/bin/setpriv --reuid/--regid/--init-groups` 切换身份后执行 Podman，**不以 root 运行容器**，也不需要容器守护进程/socket。
- **目录与从属 ID**：`runtime::RuntimeSettings` 使用 `[runtime]` 配置：状态根 `/var/lib/ovonas-runtime/<uid>`（0700，映射用户所有，`XDG_DATA_HOME` 保存 rootless 镜像/容器）、运行时根 `/run/ovonas-runtime/<uid>`（0700，`XDG_RUNTIME_DIR`）。root Helper 首次访问时在 `/etc/subuid`、`/etc/subgid` 为用户确保 65536 从属 ID 区间（已有条目保留、检测重叠、原子写入、拒绝符号链接）。
- **探测与解析**：`podman version --format`、`podman info --format '{{.Host.Security.Rootless}}'`、`podman ps -a --format json`、`podman images --format json`、`podman logs --tail 200 <id>`；兼容 Podman 4.x 与 6.x 输出；`runtime=podman`、`mode=rootless`、不暴露 socket。缺 Podman 或非 rootless 时状态页给出明确提示。
- **管理与监控**：`podman stats --no-stream --format json` 合并到容器列表（CPU/内存/网络/块 I/O 快照）；`runtime_container_create` 使用受控 `podman run -d` 模板（端口≥1024、环境变量、命名卷/受限宿主卷、命令参数、重启策略、`ovonas.autostart` 标签）；`runtime_list_images`、`runtime_image_pull` 支持镜像管理；`registry.rs` 通过固定 Docker Hub API（`hub.docker.com`）提供搜索/下载/分页；当前用户加速源包含 `docker.1ms.run`/`1ms.run` 时，搜索优先走固定的 `1ms.run/api/v1/registry/search` 公开接口；Docker Hub 不可达时也会回退到该接口（失败返回 `runtime.registry_unavailable`）。
- **Compose/网络**：Compose 项目文件位于 `<state_dir>/<uid>/compose/<project>/compose.yaml`；`runtime_compose_action` 通过 `podman-compose -p <project> -f compose.yaml <up -d|start|stop|restart|down>` 在用户态执行（检测 podman-compose 1.0.x 的 `exit code: N` 嵌套失败），`remove` 先 down 再删除项目目录；`runtime_network_*` 通过固定模板管理 Podman 网络。
- **偏好设置**：`RuntimeSettings` 在 `<state_dir>/prefs/<uid>.json`（root 0600）保存加速源、代理（密码不回显，`has_password`）、`service_enabled`、`auto_start`、所选存储池与挂载根路径；加速源写入用户态 `.config/ovonas/registries.conf` 并以 `CONTAINERS_REGISTRIES_CONF` 注入（始终显式包含 `docker.io` 官方默认源，自定义加速源作为优先 mirror，失败后回退到默认源）；代理通过 `HTTP_PROXY/HTTPS_PROXY/NO_PROXY` 注入。停用服务会 `podman stop --all --time 2` 并阻止创建/启动/拉取/Compose up；`runtime_autostart` 在 Core 启动后启动带 `ovonas.autostart=true` 的容器。
- **存储位置**：`GET /runtime/preferences` 返回 `storage_pool_id` 与实际 `storage_path`；`PUT /runtime/preferences/storage` 选择已挂载存储池或 `null`（系统默认），票据摘要绑定存储池 ID。Core 从存储池记录解析挂载点并验证在线；Helper 独立验证挂载点、写入池内 `.ovonas/runtime/<uid>`、为池根目录补最小执行位并写入用户态 `.config/containers/storage.conf`（driver 保持 vfs/overlay）。切换时停止全部容器并等待停止，通过白名单用户态 `cp -a -- <旧目录> <新目录>` 迁移容器/镜像数据，目标已有数据时拒绝覆盖，成功后清理旧副本。`.ovonas` 为池根内部目录，文件列表跳过，文件操作/WebDAV/FTP 对 `.ovonas` 及其子路径返回 forbidden，且禁止在池根新建同名目录。
- **变更票据**：`container.create/start/stop/restart/remove`、`image.pull/remove`、`compose.manage`、`network.manage`、`runtime.settings` 均绑定动作/目标/摘要；Helper 先枚举当前用户态对象、校验状态与票据字段，再消费票据执行固定模板并写审计；容器启停超时 75s，拉取/创建/Compose 长操作 900s。用户态命名空间内的全部容器均可管理（不再限制 `ovonas.managed` 标签，标签用于标识托管/自动启动）。
- **清理与边界**：删除 Linux 用户前 Helper 枚举并用 `podman rm --force` 清理该用户托管/全部用户态容器并删除该 UID 的状态目录，避免 UID 复用继承旧容器；不做 exec、任意 Podman 参数或 `--privileged`。应用商店部署使用本地 Catalog 与 Compose 安全子集（`ovonas_common::app`），Helper 独立复算 Compose SHA-256 与票据并复用固定 `podman-compose` 模板；安装失败不写 `installed_apps`，卸载只删应用项目目录与记录，保留命名卷数据。

### 5.4 存储安全模型

- 设备标识只接受 `/dev/disk/by-id/...` / `by-partuuid` / `by-uuid` 稳定路径；`/dev/sdX` 只能展示不能作为授权目标。
- 系统盘保护：根、`/boot`、`/efi`、swap、内核 `root=`、`fstab`、LVM/LUKS/DM 依赖链独立判定；软/硬锁。
- 命令白名单：`mkfs.ext4`、`mkfs.btrfs`、`mount`、`umount`、`btrfs`、`wipefs`、`blkid`、`findmnt`、`smartctl`、`e2fsck`、`smbcontrol`、`smbpasswd`、`networkctl`（仅 `reload` / `reconfigure <接口>`）、`resolvectl`（仅 `flush-caches`）、`systemctl`（仅 `restart systemd-resolved.service`）、`sysctl`（仅 `-p /etc/sysctl.d/90-ovonas-network-performance.conf`）、`chpasswd`（无参数，stdin 传入，密码零化）、`useradd`/`usermod`/`userdel`/`groupadd`/`groupmod`/`groupdel`（严格固定模板，拒绝 `-r`/shell/任意参数）、`exportfs`、`podman`（仅固定版本/rootless 探针/镜像/日志/启停重启删除/rmi 模板）、`podman-compose`（仅 `--version` 与固定 `-p <项目> -f compose.yaml <up -d|start|stop|restart|down>` 模板）、`sfdisk`、内部 `ovonas-zerofill`。
- Btrfs 多设备 UUID 解析：同时扫描 `/dev/disk/by-uuid` 与 `/sys/fs/btrfs/<uuid>/devices/<kernel>`，保证任意成员作为挂载源都能匹配。
- 池根目录属主：创建/导入成功后按任务发起者宿主 UID/GID 设置挂载点属主；权限为 `1777`（sticky），让所有映射用户可创建自己的顶层条目且不能删除/改名他人条目。
- 用户目录隔离：`users.uuid` 为稳定用户 UUID（迁移 0012 生成）；Helper 收到 `FileIdentity.user_uuid` 后自动把文件操作限制在 `<pool>/<uuid>/`（首次写入按 0700 创建、属主必须匹配当前 UID），文件管理/WebDAV/FTP 均只看到该用户目录内的内容；回收站按 UID 隔离且元数据保存逻辑路径。
- 销毁/删除：销毁任务成功后在任务执行器中删除池记录并清理关联告警；`DELETE /storage/pools/{id}` 仍保留为仅删记录接口。
- Btrfs 在线扩容：`POST /storage/pools/{id}/expand`（Administrator + `storage.btrfs.device_add` 票据）选择空闲整盘；Core 预检池状态/实际挂载状态/成员占用/系统盘锁定/是否已有文件系统签名；未挂载会直接 409 并同步状态为 unmounted；任务经 Helper 校验挂载 UUID 与 Btrfs 类型、目标设备是干净整盘且无分区/文件系统/挂载，再执行 `btrfs device add <device> <mount_path>`；成功后任务执行器向 `pool_members` 追加成员，后续容量与成员列表刷新可见。
- 开机自动挂载：Core 启动时仅对上次状态为 `online` 且全部成员盘在线的池调用 Helper `storage_auto_mount`（内部无票据操作，路径策略 + 挂载身份/文件系统类型校验 + 同步执行审计；已挂载且 UUID/类型匹配时幂等跳过 `mount`）。用户主动卸载的池、成员缺失或缺失恢复后的池不自动挂载。
- 离线自动卸载：`storage_monitor` 发现成员缺失 → 调用 Helper `storage_auto_unmount`（`umount -l`，无票据内部操作，记 Helper 审计与 Core 审计）→ 池状态 `missing`，写 `storage_alerts`；用户可关闭告警（`dismissed_at`），磁盘恢复后清除告警并把状态改回 `unmounted`。

## 6. 数据模型（SQLite 迁移 0001–0009）

| 迁移 | 表/内容 |
|---|---|
| 0001 | `tasks`、`audit_events`、`admin_users`、`sessions` |
| 0002 | 用户/组/组成员/宿主 UID 映射相关表 |
| 0003 | `pools`、`pool_members`、任务 cancel 标记 |
| 0004 | 共享表（SMB/WebDAV/FTP/NFS 共用） |
| 0012 | 用户稳定 UUID（个人目录隔离） |
| 0013 | 简化共享：非 NFS 清空共享级 ACL/guest/子路径（个人目录布局） |
| 0014 | 文件共享四协议开关（`share_protocols`）与首次从 `config.toml` 导入 |
| 0005 | NFS 共享扩展 |
| 0006 | WebDAV 死属性持久化 |
| 0007 | `storage_alerts`（池离线告警，FK 级联删除，dismissed_at） |
| 0008 | `users.is_super_admin`（首个管理员受保护标记 + 唯一索引；旧安装提升最早启用的管理员） |
| 0009 | 删除 `users.password_hash`：统一使用映射的 Linux 账号密码（PAM） |

迁移前 Core 用 `VACUUM INTO` 备份到 `/var/lib/ovonas/backups`；SQLite 开启 `foreign_keys`。

## 7. 共享服务

- **协议开关**：设置 → 文件共享只有 4 个协议开关（SMB / WebDAV / FTP / NFS，持久化在 `share_protocols` 表；首次启动从 `config.toml` 的 `*_enabled` 导入一次）。不再逐条创建共享记录；协议启用后自动暴露所有**在线**存储池（`pools.status = online`）。WebDAV/FTP 由 `share_runtime` 监督任务按开关热启停监听；SMB/NFS 切换时实时调用 Helper 生成/删除配置并重载。NFS 的客户端列表为协议级 `nfs_clients`（必须显式 IP/CIDR，禁止 `*`，默认 `127.0.0.1/32`）。
- **SMB**：Helper 生成 `smb.conf` include 片段（每在线存储池一个共享，工作组成员、`map to guest = Never`、`guest ok = no`、`hide unreadable = yes`），`smbcontrol smbd reload-config` 重载；Samba 以登录用户对应的宿主机身份访问，由个人 UUID 目录（0700）与 Linux 文件权限隔离。生成的配置显式禁用宿主默认 `[homes]`、`[printers]`、`[print$]` 与打印共享；`smbpasswd -a -s`（stdin，密码零化）同步 ovoNAS 用户密码到 Samba。
- **NFS**：生成 `/etc/exports.d/ovonas.exports` 并 `exportfs -ra`；只使用显式 `nfs_clients`；`sec=sys`。
- **WebDAV**：Core 进程内 `dav-server` 自定义 `DavFileSystem` → Helper 文件 RPC；URL `/<存储池名>/...` 映射到当前用户的 UUID 目录（`/*` 入口按在线存储池自动提供）；启用 `server.tls` 后自动以 HTTPS 提供（证书缺失/无效拒绝启动明文）；PROPPATCH 死属性按用户与池持久化到 `webdav_properties` 表；删除进入回收站。FTP/FTPS 虚拟根列出在线存储池，`/<存储池名>/...` 映射到个人 UUID 目录，启用 TLS 时强制控制/数据通道 FTPS。
- **FTP/FTPS**：Core 进程内 `libunftp`，自定义认证（Helper PAM + 限流 + 审计）；流式分块读写；启用 TLS 时强制控制与数据通道。

## 8. 前端结构

- 技术栈：React 19 + TypeScript + Vite 7 + TanStack Query 5，无 UI 组件库。
- 路由：hash 路由，`#/dashboard`、`#/files`、`#/recycle`、`#/shares`、`#/containers`（旧 `#/docker` 兼容）、`#/store`、`#/settings/{about,system,logs,users,storage}`、`#/settings/storage/{poolId,new}`；旧 `#/storage`、`#/users` 兼容解析到设置子页。
- 设计语言：全宽内容工作区（`content--wide`）、左侧内部位置/分类栏、卡片分区、紧凑表格、无渐变/无重阴影；深色模式跟随系统并可手动切换。
- 全局 Provider：`ReauthProvider`（二次认证弹窗/票据）、`UndoProvider`（右下角撤销栈、2 秒读条自动隐藏）、`TaskTipsProvider`（右下角任务提示，刷新后从 Core 恢复未完成任务）。
- 主要组件：`Select`（自定义下拉）、`ContextMenu`（右键菜单）、`TaskProgress`（完整/紧凑）、`Notice`（右下角操作提示）、`FileWorkspace`（位置栏 + 固定文件夹 + 内容区）。
- 文件页交互：统一根视图、固定文件夹（拖入固定/上下排序/取消）、框选、Ctrl/Shift 多选、快捷键、拖拽移动（行 → 目录/固定项）、右键菜单、重命名弹窗、后台任务进度。
- 存储详情页：Btrfs 已挂载池显示「在线扩容」；弹窗只列出空闲整盘，提交后经重新认证与票据启动任务并在右下角显示进度。
- 容器管理页：显示 Podman 用户态状态/映射用户/存储路径；容器表支持日志抽屉与启动/停止/重启/删除（带二次认证），镜像表支持删除；外部容器只读展示。
- 容器管理页（`pages/containers/`）：内部分类「概览 / 容器 / Compose / 本地镜像 / 镜像仓库 / 网络」；概览健康卡与 CPU/内存/网络趋势图；容器卡片（统计/搜索/日志/启停重启删除/添加容器）；Compose 项目卡与新建；本地镜像与镜像仓库（分页/下载/拉取）；网络与加速源/代理设置弹窗与存储空间选择弹窗。
- 设置页：`SettingsShell` 内部分类；关于（系统信息/服务/依赖）、系统（基础设置写回、网络接口、systemd 服务状态）、日志（筛选/分页/清空/服务端归档策略与立即归档弹窗）、用户、存储；子页嵌入时隐藏重复 PageHeader。

## 9. 部署

- `deploy/install.sh`：幂等安装；创建 `nas` 用户、目录、units、tmpfiles、PAM service、二进制与 Web；生成 `/etc/ovonas/config.toml`。
- Core unit：`User=nas`，无 capabilities，`ProtectSystem=strict`，`PrivateTmp=yes`，只读大部分文件系统，`ReadWritePaths=/var/lib/ovonas /var/log/ovonas /run/ovonas`。
- Helper unit：root，共享宿主机挂载命名空间；`PrivateTmp=no`、`ProtectSystem=no`、`ProtectKernelTunables=no`、`ProtectControlGroups=no`；`RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK`；`SystemCallFilter=@system-service @mount seccomp sethostname setdomainname`；`MemoryDenyWriteExecute=no`。`NoNewPrivileges=no` 是用户态 Podman 调用 setuid `newuidmap/newgidmap` 的必要条件（Helper 本身已是 root）。
- 严格池根：由 Helper `policy::ensure_mount` 强制 `pool_root`，不要用 `ProtectSystem=strict` / `ReadWritePaths` 给 Helper 做挂载沙箱（会导致私有 mount namespace）。
- PAM：专用 `/etc/pam.d/ovonas`；无 PAM 时 Helper fail-closed。
- 数据库首次启动自动迁移；升级前自动备份。

## 10. 当前已实现边界与后续

已实现且动态验证：设置引导、认证/RBAC、存储池全流程（含 Btrfs 多盘、删除合并、离线自动卸载告警）、文件管理全套交互与回收站、后台任务、SMB/NFS/WebDAV/FTP(S)、审计日志浏览器/清空/归档、设置拆分子页、依赖只读探测、用户态 Podman 运行时探测、当前用户容器/镜像管理（启停重启删除/日志/镜像删除）及票据链。

尚未实现/已知限制：

- 应用商店仅支持本地 Catalog 的安全 Compose 子集（禁止特权/host 网络/设备/bind mount/变量占位）；不支持 Git 拉取、GPG 验签、变量展开与本地 Override 三方合并。Podman 不自动安装；容器管理仅覆盖当前登录用户的 rootless 命名空间，不提供 exec 或任意 Podman 参数。
- WebDAV LOCK 为进程内 FakeLs，不跨进程/重启持久化。
- Btrfs 设备移除/替换/Balance 未开放；RAID5/6 禁用。
- Core 管理面已内置 HTTPS（`[server.tls]`）；本地 CA/证书轮换仍待补。
- 网络配置已支持 commit-confirm 写操作（systemd-networkd/resolved/sysctl；120 秒未确认自动回滚；DoH 由 Core 本地回环代理转发）；无完整备份/恢复/发布分发 CLI 闭环。
- `IdentityRemove` 无独立票据（仅影响对应映射，使访问 fail-closed）。

- 文件管理路由与展示：`#/files?pool=<id>&path=<folder...>` 中只有在 `path` 非空时才会使用 `pool` 进入文件夹视图；`pool` 加空路径会归一化为统一根。统一根只聚合各存储池根目录下的文件夹（过滤文件），上传入口仅在文件夹内显示；`FileWorkspace` 不再提供按存储池挂载的侧栏入口。
