# ovoNAS 架构总览（2026-12-12）

> 本文是**审查用**的完整架构图与边界说明。它描述“现在代码实际长什么样”，
> 不重复产品规格；规格见 [`../ovonas.md`](../ovonas.md)，决策理由见
> [`adr/`](adr/README.md)。
>
> 阅读顺序建议：先看第 1 节的一页图，再看进程/仓库/安全边界，
> 最后按数据流核对实现。

---

## 1. 一页图

```text
                         ┌──────────────────────────────┐
                         │ 浏览器 SPA（React）           │
                         │ Cookie + CSRF + X-Ovonas-*   │
                         └──────────────┬───────────────┘
                                        │ HTTP(S) /api/v1
┌──────────────┐                        ▼
│ ovocli       │──────────────► ┌──────────────────────────────┐
│ （只走 API） │                │ ovonas-core（user: nas）      │
└──────────────┘                │ 认证/会话/RBAC · 业务编排     │
                                │ Task Manager · SQLite · 审计  │
                                │ 静态资源托管（web/dist）      │
                                └───────┬──────────────┬───────┘
                                        │ Unix socket  │ SQLite
                                        │ JSON 帧      │ + audit.log
                                        ▼              ▼
                                ┌──────────────────────────────┐
                                │ ovonas-helper（root）         │
                                │ 白名单 RPC · 票据校验 · 限流  │
                                │ 存储执行 · 文件权限执行 · 审计│
                                └───────┬──────────────┬───────┘
                                        │              │
                          PAM service `ovonas`      Linux 原生能力
                          （sudo 密码校验）          mount/mkfs/btrfs/
                                                     smartctl/wipefs…
                                        │
                                        ▼
                                存储池挂载点 / 用户数据
```

**三条铁律：**

1. Core 永远不以 root 运行，也不直接执行特权命令；
2. Helper 不相信 Core 传来的“已检查”结论，所有高危参数自己重算；
3. 用户文件访问只有一条路径：Core → Helper → 以目标 UID/GID 执行。

---

## 2. 进程与部署拓扑

```mermaid
flowchart TB
  subgraph HOST["Linux 宿主机（Debian 优先）"]
    subgraph SYSTEMD["systemd"]
      SOCK["ovonas-helper.socket<br/>/run/ovonas/helper.sock<br/>nas:nas 0600"]
      HSVC["ovonas-helper.service<br/>User=root<br/>白名单 RPC"]
      CSVC["ovonas-core.service<br/>User=nas<br/>CapabilityBoundingSet="]
    end

    subgraph DATA["持久化"]
      DB[("SQLite<br/>/var/lib/ovonas/database/ovonas.db")]
      BK[("升级前备份<br/>/var/lib/ovonas/backups")]
      AL["审计 JSONL<br/>/var/log/ovonas/audit.log"]
      CFG["/etc/ovonas/config.toml<br/>root:nas 0640"]
      WEB["/usr/lib/ovonas/web/dist<br/>静态资源"]
      KEY["/var/lib/ovonas/helper-ticket.key<br/>Helper 独占 0600"]
    end

    subgraph LINUX["Linux 原生机制"]
      PAM["PAM service ovonas"]
      DEV["块设备 / sysfs / SMART"]
      MNT["mount / umount / mkfs / btrfs / wipefs"]
      UID["setfsuid / setfsgid + capabilities"]
    end

    SOCK -->|socket activation| HSVC
    CSVC -->|connect + SO_PEERCRED| SOCK
    CSVC --> DB
    CSVC --> BK
    CSVC --> AL
    CSVC --> CFG
    CSVC --> WEB
    HSVC --> KEY
    HSVC --> PAM
    HSVC --> DEV
    HSVC --> MNT
    HSVC --> UID
    HSVC --> AL
  end

  CLIENT["浏览器 / ovocli"] -->|HTTPS 终止于 Core 或反向代理| CSVC
```

**部署参数（来自 `deploy/`）：**

| 项 | Core | Helper |
|---|---|---|
| 用户 | `nas` | `root` |
| 能力 | 空（`CapabilityBoundingSet=`） | 保留 root 必需能力 |
| 文件系统 | `ProtectSystem=strict`，只写 `/var/lib/ovonas`、`/var/log/ovonas`、`/run/ovonas` | `ProtectSystem=no`（默认宽松模式），可挂载任意池 |
| 网络 | AF_UNIX / AF_INET / AF_INET6 | AF_UNIX / AF_INET / AF_INET6 |
| 调用过滤 | `@system-service` | `@system-service @mount` |
| 设备 | `PrivateDevices=yes` | `PrivateDevices=no` |
| socket | 连接方 | `SocketUser=nas SocketMode=0600` |

> P0 阶段 TLS 尚未启用（配置只解析）；生产建议由 Core 或显式反向代理终止 HTTPS。

---

## 3. 多仓库与依赖拓扑

```mermaid
flowchart TB
  UMB["ovonas（超项目）<br/>workspace + deploy + docs + ovonas.md"]

  subgraph CRATES["crates/* 子模块"]
    COMMON["ovonas-common<br/>契约：config/error/rpc/audit/auth/task"]
    RPC["ovonas-rpc<br/>socket/frame/peer/ticket/client/server"]
    PAM["ovonas-pam<br/>PAM 密码校验"]
    STORAGE["ovonas-storage<br/>设备/文件系统/挂载/安全判定（纯逻辑）"]
    HELPER["ovonas-helper<br/>root 特权执行"]
    CORE["ovonas-core<br/>API/会话/RBAC/任务/SQLite"]
    CLI["ovonas-cli<br/>ovocli"]
  end

  WEB["web（子模块）<br/>React + TS + Vite"]

  COMMON --> RPC
  COMMON --> STORAGE
  COMMON --> CLI
  RPC --> PAM
  RPC --> HELPER
  STORAGE --> HELPER
  PAM --> HELPER
  COMMON --> CORE
  RPC --> CORE
  STORAGE --> CORE
  WEB -.构建产物.- UMB
```

依赖规则（防止骨架长歪）：

| 规则 | 原因 |
|---|---|
| `common` 不依赖任何业务 crate | 公共契约必须最稳定 |
| `helper` 不依赖 `core` | 特权侧不能复用 Core 的身份判断 |
| `core` 不直接执行特权命令 | 所有特权操作只经 RPC → Helper |
| `cli` 只依赖 `common` + HTTP 客户端 | CLI 不得绕过 Core/Helper |
| `storage` 是纯逻辑 | 只生成计划与命令，不执行 |

---

## 4. Core 内部结构

```mermaid
flowchart LR
  subgraph CORE["ovonas-core（nas）"]
    MAIN["main.rs<br/>配置/日志/迁移/启动"]
    APP["app.rs<br/>Router + 审计中间件 + SPA 托管"]
    API["api/*<br/>auth/users/groups/system/storage/files/<br/>tasks/audit/settings/health/openapi"]
    SESS["session/*<br/>cookie / login / password / admin"]
    TASKS["tasks/*<br/>状态机 / worker / runner"]
    STOREREPO["storage/mod.rs<br/>池记录仓库"]
    AUDIT["audit.rs<br/>SQLite + JSONL 双写"]
    DB["db.rs<br/>sqlx pool + 迁移/备份"]
    SET["settings.rs<br/>config.toml 白名单编辑"]
    CLOCK["clock.rs<br/>可注入时钟"]
  end

  APP --> API
  API --> SESS
  API --> STOREREPO
  API --> TASKS
  API --> AUDIT
  API --> SET
  TASKS --> STOREREPO
  TASKS --> AUDIT
  MAIN --> APP
  MAIN --> DB
  SESS --> DB
  STOREREPO --> DB
  AUDIT --> DB
```

### Core 的职责边界

- **认证与授权**：Argon2id 登录、内存会话、Cookie/CSRF、RBAC。
- **业务编排**：把 HTTP 请求翻译成 RPC；不碰用户数据、不执行特权命令。
- **任务**：SQLite 持久化状态机、目标互斥、重启恢复、SSE 进度。
- **审计**：所有 HTTP 访问与高危操作写 `audit_events`，并镜像到 JSONL。
- **静态资源**：`ServeDir` + SPA fallback 到 `index.html`。

### API 路由表（`/api/v1`）

| 分组 | 方法与路径 | 权限 |
|---|---|---|
| 健康 | `GET /health`、`GET /openapi.json` | 匿名 |
| 认证 | `POST /auth/login`、`POST /auth/logout`、`GET /auth/session`、`POST /auth/reauth` | 登录/匿名 |
| 系统 | `GET /system/info`、`/system/metrics`、`/network`、`/services`、`/dependencies` | SystemView |
| 用户 | `GET/POST /users`、`GET/PATCH/DELETE /users/{id}` | UserManage |
| 组 | `GET/POST /groups`、`POST/DELETE /groups/{id}/members/{user_id}` | UserManage |
| 设置 | `GET/PATCH /settings` | ConfigView / ConfigEdit |
| 共享 | `GET/POST /shares`、`GET/PATCH/DELETE /shares/{id}` | ShareConfig |
| 运行时 | `GET /runtime`、`GET /runtime/containers`、`POST /runtime/install` | SystemView / AppManage |
| 应用 | `GET /apps`、`GET /apps/{id}`、`POST /apps/{id}/install` | SystemView / AppManage |
| 存储只读 | `GET /storage/devices`、`GET /storage/pools`、`GET /storage/pools/{id}` | StorageView |
| 存储高危 | `POST /storage/pools/plan`、`POST /storage/pools`、`POST /storage/pools/import`、`POST .../{id}/mount|unmount|scrub|destroy`、`DELETE .../{id}`、`POST /storage/devices/{stable_id}/wipe` | StorageDestructive / MountControl |
| 文件 | `GET/PUT/DELETE /storage/pools/{id}/files`、`GET .../files/content`、`POST .../dirs` | FileRead / FileWrite |
| 任务 | `GET /tasks`、`GET /tasks/{id}`、`GET /tasks/{id}/events`、`POST /tasks/{id}/cancel` | 按任务归属 |
| 审计 | `GET /audit`、`GET /audit/events` | AuditView |

### 会话与认证

```mermaid
sequenceDiagram
  autonumber
  participant B as 浏览器
  participant C as Core
  participant D as SQLite
  participant H as Helper
  participant P as PAM

  B->>C: POST /auth/login {username,password}
  C->>D: SELECT users …
  C->>C: Argon2id 校验 + 失败计数
  C-->>B: Set-Cookie(HttpOnly,SameSite=Lax)<br/>JSON{user,csrf_token}
  B->>C: 后续请求 Cookie + X-CSRF-Token
  C->>C: 内存会话校验（8h 绝对 / 30min 闲置）

  B->>C: POST /auth/reauth {admin_user,password,op,target,digest}
  C->>H: VerifyPassword（密码只转发，不落日志）
  H->>P: pam_authenticate(service=ovonas)
  P-->>H: 成功/失败
  H-->>C: 一次性票据（HMAC 签名，120s）
  C-->>B: {token,op,target,expires_at}
```

### 高危操作：计划 → 票据 → 执行

```mermaid
sequenceDiagram
  autonumber
  participant B as 浏览器/CLI
  participant C as Core
  participant H as Helper
  participant OS as Linux

  B->>C: POST /storage/pools/plan {spec}
  C->>H: StorageListDevices（只读）
  H-->>C: 设备 + 系统盘判定 + SMART
  C-->>B: {plan,target,operation_digest,warnings,blockers}
  B->>C: POST /auth/reauth {op,target,digest}
  C->>H: VerifyPassword → 票据
  H-->>C: ticket
  B->>C: POST /storage/pools {ticket,digest,spec}
  C->>C: 建 Task（queued）
  C->>H: StorageCreatePool（票据 + 计划）
  H->>H: 1) 重算 target/digest<br/>2) 消费票据<br/>3) 重扫设备 + 系统盘三级判定<br/>4) 命令白名单校验
  H->>OS: mkfs → mount → 探测 UUID
  H-->>C: 逐步结果
  C->>C: 任务状态 → succeeded/failed
```

### Task 状态机

```mermaid
stateDiagram-v2
  [*] --> queued
  queued --> running: worker 取出
  queued --> cancelled: 取消（立即）
  running --> succeeded: 全部步骤成功
  running --> failed: 任一命令失败/校验失败
  running --> cancelled: 取消（仅标记 cancel_requested）
  running --> interrupted: Core 重启时仍在 running
  succeeded --> [*]
  failed --> [*]
  cancelled --> [*]
  interrupted --> [*]
```

- 同一 `target` 的未结束任务由 DB 部分唯一索引互斥。
- `running` 只能“请求取消”；Helper 不提供取消点时不会假装已取消。
- 重启把残留 `running` 标为 `interrupted`，**不自动重试**任何危险操作。

---

## 5. Helper 内部结构

```mermaid
flowchart LR
  subgraph HELPER["ovonas-helper（root）"]
    SERVICE["service.rs<br/>白名单分发 / 票据 / 限流"]
    STOREXEC["storage/mod.rs<br/>独立重扫 / 计划重建 / 命令执行"]
    FILES["files.rs<br/>UID/GID 切换 / openat / 分块 / 回收站"]
    CMDS["commands.rs<br/>命令白名单 + 参数校验 + 超时"]
    SYS["system.rs / metrics.rs / network.rs /<br/>services.rs / dependencies.rs"]
    THROTTLE["throttle.rs<br/>二次认证失败限流"]
    AUDIT["audit.rs<br/>JSONL 追加"]
    STATE["HelperState：verifier / tickets /<br/>audit / throttle / executor / host / files"]
  end

  SERVICE --> STOREXEC
  SERVICE --> FILES
  SERVICE --> SYS
  SERVICE --> THROTTLE
  SERVICE --> AUDIT
  STOREXEC --> CMDS
  FILES --> STATE
```

### RPC 白名单（`KNOWN_METHODS`，共 27 个）

| 类别 | 方法 |
|---|---|
| 基础 | `ping`、`get_system_info`、`verify_password`、`consume_ticket` |
| 只读 P1 | `get_system_metrics`、`get_network_info`、`get_service_status`、`check_dependencies` |
| 存储只读 | `storage_list_devices` |
| 存储高危（票据） | `storage_create_pool`、`storage_import_pool`、`storage_mount`、`storage_unmount`、`storage_scrub`、`storage_destroy_pool`、`storage_wipe_device` |
| 文件 | `file_list`、`file_stat`、`file_mkdir`、`file_delete`（票据）、`file_write_open/chunk/close/abort`、`file_read_open/chunk/close` |

**帧协议：** 4 字节大端长度前缀 + JSON envelope；1 MiB 上限；未知方法/协议版本不匹配直接拒绝并审计。

### Helper 的文件安全模型

```text
Core 传入：pool_id + mount_path + 相对路径 + 目标 uid/gid/groups(可选 username)
   │
   ├─ 1. mount_path 必须是 /proc/self/mountinfo 中的 ext4/btrfs 挂载点
   │      拒绝 /、/boot、/etc、/usr、/var、/proc、/sys、/dev、/run、/home、/root
   ├─ 2. 逐级 openat(O_DIRECTORY|O_NOFOLLOW)，拒绝 ..、绝对路径、空组件、NUL
   ├─ 3. setfsgid/setfsuid 到目标身份；附加组来自宿主机 NSS（getgrouplist）
   ├─ 4. 清空当前线程 effective capabilities（防 CAP_DAC_OVERRIDE 绕过权限位）
   ├─ 5. 所有操作完成后恢复 caps → fsgid/fsuid → 附加组
   └─ 6. 删除只移动到 .ovonas-trash/<uid>/，写恢复元数据；上传临时文件原子 rename
```

> 非 root（`allow_non_root=true` 的开发模式）只允许操作与进程相同的 UID/GID，
> 并把“存在的目录”当作池根；生产路径仍执行完整 mountinfo 校验。

---

## 6. 数据模型（SQLite）

```mermaid
erDiagram
  USERS ||--o{ GROUP_MEMBERS : "member"
  GROUPS ||--o{ GROUP_MEMBERS : "contains"
  POOLS ||--o{ POOL_MEMBERS : "has"
  POOLS ||--o{ SHARES : "exposes"
  USERS ||--o{ TASKS : "owner（逻辑关联，无 FK）"

  USERS {
    int id PK
    text username UK
    text display_name
    text role
    int host_uid
    int host_gid
    text password_hash
    int disabled
    text created_at
    text updated_at
  }
  GROUPS {
    int id PK
    text name UK
    int gid UK
    text created_at
  }
  GROUP_MEMBERS {
    int group_id FK
    int user_id FK
  }
  TASKS {
    text id PK
    text kind
    text status
    text target
    text payload
    text progress
    text result
    text error
    int owner
    text audit_id
    int cancel_requested
    text created_at
    text updated_at
  }
  AUDIT_EVENTS {
    text id PK
    text at
    text source
    text actor_kind
    text actor_name
    int actor_uid
    text action
    text target
    text outcome
    text request_id
    text detail
  }
  POOLS {
    text id PK
    text name UK
    text fs_type
    text fs_uuid UK
    text mount_path
    text data_profile
    text metadata_profile
    text status
    text origin
    text created_at
    text updated_at
  }
  POOL_MEMBERS {
    text pool_id FK
    text stable_id
    text stable_id_kind
    text role
    text added_at
  }
  SHARES {
    text id PK
    text name UK
    text protocol
    text pool_id FK
    text path
    int read_only
    int guest_ok
    int enabled
    text comment
    text allowed_users
    text allowed_groups
    text nfs_clients
    text created_at
    text updated_at
  }
```

补充：

- `admin_users` 是 P0 遗留表，迁移时数据复制到 `users`，不再写入；
  但 `sessions.token_hash → admin_users.id` 的外键仍指向旧表，属于已知 schema 债。
- `sessions` 表已建但当前会话在内存；为将来持久化/多实例预留。
- `audit_events.actor_name/actor_uid` 是审计快照，不与 `users` 建 FK；
  用户改名/删除后历史审计仍保留当时的值。
- `tasks.owner` 是逻辑关联，不建 FK；任务结果不替代审计。
- 设置不落 DB，直接编辑 `config.toml` 的白名单字段并保留备份。
- 审计只追加，不提供 UPDATE/DELETE 路径。

---

## 7. 存储栈与系统盘保护

```mermaid
flowchart TB
  A["sysfs / /proc/mounts / /dev/disk/by-*"] --> B["设备发现<br/>device/*"]
  B --> C["安全判定<br/>safety/*：系统盘三级保护"]
  C --> D["计划生成<br/>pool/plan.rs：纯逻辑 + 命令列表"]
  D --> E["operation_digest<br/>Core 与 Helper 独立重算"]
  E --> F["Helper 命令白名单<br/>commands.rs"]
  F --> G["CommandExecutor<br/>固定程序 + 参数校验 + 超时"]
  G --> H["mkfs / mount / btrfs / wipefs / smartctl"]
```

系统盘三级判定来源：

1. 当前根挂载点及其底层块设备（含 LVM/LUKS/DM 上游链）；
2. `/boot`、`/efi`、swap 所在设备；
3. `/etc/fstab` 中同盘分区、内核 cmdline `root=`；
4. 无法确定用途时**默认锁定**；软锁只能对当前操作手动解锁，Helper 仍会重新判定。

存储语义三分：

| 操作 | 含义 | 是否破坏数据 |
|---|---|---|
| 卸载 | 只 `umount` | 否 |
| 删除管理记录 | 从 ovoNAS 移除池记录 | 否 |
| 销毁池 | 卸载 + 擦除文件系统签名 | 是（高风险） |
| 清空磁盘 | `wipefs` 签名擦除；完全清零待补 | 是（高风险） |

---

## 8. 文件上传/下载数据流

```mermaid
sequenceDiagram
  autonumber
  participant B as 浏览器/CLI
  participant C as Core
  participant H as Helper
  participant F as 用户文件

  rect rgb(235,245,255)
  Note over B,F: 上传（PUT /storage/pools/{id}/files?path=…）
  B->>C: 原始字节流（octet-stream）
  C->>H: FileWriteOpen（pool/path/uid/gid）
  H->>F: 创建同目录 .ovonas-upload-<uuid>（0600）
  H-->>C: session_id
  loop 每 512 KiB
    C->>H: FileWriteChunk {session_id,offset,base64}
    H->>F: write_at
  end
  C->>H: FileWriteClose
  H->>F: fsync + chmod + renameat2(NOREPLACE)
  H-->>C: FileEntry
  C-->>B: 200 {entry}
  end

  rect rgb(240,255,240)
  Note over B,F: 下载（GET .../files/content?path=…）
  B->>C: GET
  C->>H: FileReadOpen（O_NOFOLLOW）
  H-->>C: {session_id,size,etag}
  loop 直到 EOF
    C->>H: FileReadChunk {offset,len}
    H-->>C: base64 数据 + eof
    C-->>B: HTTP chunk
  end
  C->>H: FileReadClose
  end
```

- 分块上限 512 KiB（base64 后约 683 KiB），留在 1 MiB RPC 帧内。
- Core 不落盘、不缓存整个文件；上传失败会 `FileWriteAbort` 删除临时文件。
- 删除必须先 `file.delete` 票据；上传/新建只做 RBAC + Helper 的 UID/GID 权限检查。

---

## 9. 安全边界与信任模型

| 边界 | 机制 | 被攻破后的影响 |
|---|---|---|
| 浏览器 → Core | Cookie(HttpOnly/SameSite) + CSRF + 会话 8h/30min + 登录限流 | 可调用该用户有权限的 API，但高危操作仍需 PAM 密码 |
| Core → Helper | `SO_PEERCRED` 校验对端 uid == `nas`；socket 0600；帧上限 | 若 Core 被攻破，可发起 RPC，但**没有密码无法获得票据**，且 Helper 独立重扫/重算 |
| Helper → OS | 固定程序白名单、参数校验、`@mount` seccomp、超时、目标互斥 | 仍具备 root 权限；爆炸半径由白名单与参数校验约束 |
| 用户 → 用户数据 | Helper 以目标 UID/GID + NSS 附加组执行，清空 effective caps | 只能访问目标用户本来就有权限的文件；不能借 root 绕过 DAC |
| 票据 | HMAC-SHA256，绑定 op/target/digest/nonce/120s，一次消费 | 伪造/过期/目标不符/重放均被拒绝；NOPASSWD 也必须输密码 |
| 审计 | Core 写 SQLite + JSONL，Helper 写 JSONL；同一 request/audit id | 单侧日志被删仍可从另一侧关联；审计不替代授权 |

**明确不在当前范围：** TLS（P5）、多实例 Core、会话持久化、完全清零、Samba/NFS/WebDAV、Docker/Catalog。

---

## 10. 前端结构

```mermaid
flowchart LR
  MAIN["main.tsx"] --> APP["App.tsx"]
  APP --> ROUTES["routes.ts<br/>hash 路由"]
  APP --> LAYOUT["Layout.tsx<br/>左侧 rail + 顶栏用户盒"]
  APP --> REAUTH["ReauthProvider<br/>票据内存缓存 + 自动 X-Ovonas-Ticket"]
  APP --> THEME["ThemeToggle<br/>跟随系统 / 浅色 / 深色"]

  subgraph PAGES["pages/*"]
    DASH["Dashboard"]
    FILES["FilesPage<br/>池选择 / 目录 / 上传 / 下载 / 删除"]
    STOR["StoragePage / StorageNewPage / StorageDetailPage"]
    USERS["UsersPage"]
    SET["SettingsPage"]
    DOCKER["DockerPage（待后端）"]
    STORE["StorePage（待后端）"]
  end

  PAGES --> CLIENT["api/client.ts<br/>fetch + Cookie + CSRF + 票据 + Blob"]
  CLIENT --> EP["api/endpoints.ts<br/>路径与 DTO 形状"]
  CLIENT --> MSG["api/messages.ts<br/>problem+json 人话"]
```

页面与路由：

| 页面 | hash | 当前状态 |
|---|---|---|
| 登录 | `#/login` | 可用 |
| 主页 | `#/dashboard` | 可用（系统指标/网络/服务/依赖） |
| 文件管理 | `#/files?pool=…&path=…` | 可用（浏览/上传/下载/新建/删除回收站） |
| 存储 | `#/storage`、`#/storage/new`、`#/storage/{id}` | 可用（设备/计划/创建/导入/挂载/scrub/销毁） |
| 用户 | `#/users` | 可用 |
| 设置 | `#/settings` | 可用（config.toml 白名单字段） |
| Docker | `#/docker` | 前端完成，后端未实现 |
| 应用商店 | `#/store` | 前端完成，后端未实现 |

---

## 11. CI / 发布拓扑

```mermaid
flowchart LR
  subgraph GH["GitHub org: ovo-nas"]
    UMBRELLA["ovonas（超项目）"]
    COMMON["ovonas-common"]
    RPC["ovonas-rpc"]
    PAM["ovonas-pam"]
    STORAGE["ovonas-storage"]
    HELPER["ovonas-helper"]
    CORE["ovonas-core"]
    CLI["ovonas-cli"]
    WEB["ovonas-web"]
  end

  UMBRELLA -->|submodule| COMMON
  UMBRELLA --> RPC
  UMBRELLA --> PAM
  UMBRELLA --> STORAGE
  UMBRELLA --> HELPER
  UMBRELLA --> CORE
  UMBRELLA --> CLI
  UMBRELLA --> WEB

  subgraph CI["每个仓库独立 CI"]
    FMT["cargo fmt --check"]
    CLIPPY["cargo clippy -D warnings"]
    TEST["cargo test --all-targets"]
    CROSS["cross x86_64 + aarch64"]
    WEBTEST["npm ci + typecheck + build"]
  end
```

- 子仓库 CI 会把依赖仓库并列检出（`ovonas-common` / `ovonas-storage`），不能只 clone 自己。
- 超项目 CI 用 `--recurse-submodules` 集成验证，并跑双架构 cross。
- 发布签名密钥与 Catalog 签名密钥分开（ADR-0015，尚未实现）。

---

## 12. 当前完成度与已知缺口

| 层 | 已完成 | 缺口 |
|---|---|---|
| 契约 | config/error/rpc/audit/auth/task、37 个 RPC | 共享 NFS/SMB 密码与运行时契约已补齐 |
| 传输 | Unix socket、SO_PEERCRED、帧、HMAC 票据、socket activation | 大文件独立流通道（当前分块 RPC） |
| 认证 | Argon2id、Cookie/CSRF、会话、登录限流、PAM 二次认证 | TLS / 本地 CA（P5） |
| 用户 | CRUD、组、host_uid/host_gid 映射 | 与宿主机系统用户/组的自动同步 |
| 存储 | 设备发现、SMART、系统盘三级保护、ext4/Btrfs 创建/导入/挂载/卸载/scrub/销毁/wipefs、任务执行 | 完全清零、Btrfs 子卷/快照/balance/device add-remove、池自动对账 |
| 文件 | 浏览/上传/下载/新建/重命名/删除回收站、UID/GID + caps、符号链接防护、WebDAV/FTP | 回收站恢复/30 天清理、复制/移动 UI |
| 共享 | 基础完成 | SMB（配置 + smbpasswd 同步）、NFS、WebDAV、FTP；ACL、WebDAV LOCK/PROPPATCH、FTP TLS 待补 |
| 应用 | 基础完成 | 运行时只读探测、容器列表、本地 Catalog v1；安装/更新/卸载与 Compose 生命周期待补 |
| 发布 | 安装脚本、systemd、Debian 容器验证、双架构 CI | Updater、GitHub Releases、签名 |

---

### 12.1 审查时值得重点看的已知债务

| 债务 | 现状 | 风险/影响 |
|---|---|---|
| `storage.strict_pool_root` 已生效 | Helper 启动时读取并拒绝池根外挂载；Core 侧仍建议在计划阶段提前提示 | 需重启 Helper 才生效 |
| 会话在内存 | 重启后所有用户重新登录；多实例不共享 | 单实例可接受，但对“升级不踢人”和多副本不友好 |
| `sessions` 表指向 `admin_users` | 旧表遗留，实际未写入 | 未来切持久化会话时要补迁移到 `users` |
| Helper 身份映射 | Helper 读取 root-owned `identity.map`，文件操作以 `user_id` 查表并校验 uid/gid | Core 仍可对**已映射**用户发起文件 RPC；彻底隔离需要 per-session 证明，当前未实现 |
| 文件权限的生产路径缺少 root 集成测试 | 单元测试跑在非 root 开发分支；CI 不以 root 跑 | `setfsuid + caps` 分支需要一次特权容器/真机验证 |
| 上传覆盖无 UI | 后端 `overwrite=false` 默认拒绝，Web 没有覆盖确认 | 同名文件需要先删除；后续补“冲突 → 覆盖”对话框 |
| 回收站清理未实现 | 元数据已写，文件保留 | 30 天/5% 策略、恢复/永久删除接口待补 |
| TLS 未启用 | 配置只解析，Core 监听 HTTP | 生产必须由反向代理或 P5 本地 CA 终止 TLS |
| 大文件走分块 RPC | 512 KiB/块，10 GB 约 2 万次 RPC | 局域网可用；高延迟/高吞吐场景再上独立流通道 |
| 共享协议限制 | SMB 密码已可由 Core 同步（`smbpasswd -a -s`）；WebDAV 无 LOCK/PROPPATCH；FTP 无 TLS，RETR/STOR 用 512 MiB 内存缓冲 | 见 ADR-0020；大文件/Windows WebDAV 体验待补 |
| 应用生态限制 | 运行时只读探测 + 容器列表；Catalog 只扫本地目录；安装/更新/卸载未启用 | 需要 Compose 执行器、Task 执行器与 Git 仓库管理（ADR-0021） |

---

## 13. 审查清单（建议逐项打勾）

### 骨架与依赖
- [ ] 进程边界是否只有 Core/Helper 两个长驻进程？有没有暗中新增特权路径？
- [ ] `common` 是否仍然不依赖任何业务 crate？
- [ ] `helper` 是否没有依赖 `core`？
- [ ] `cli` 是否只依赖 `common` + HTTP？
- [ ] 超项目是否只做组合/文档/部署，不承载业务代码？

### 安全边界
- [ ] 所有高危 RPC 是否都要求票据？`file.delete` 是否也要求？
- [ ] Helper 是否对每个高危参数独立重算 target/digest，而不是相信 Core？
- [ ] 文件路径是否逐级 `O_NOFOLLOW`，回收站是否也防符号链接？
- [ ] 文件操作是否在清空 effective caps 后执行，而不是只切 `fsuid`？
- [ ] NOPASSWD sudo 用户是否仍被要求输入密码？
- [ ] 审计是否同时覆盖成功、失败、拒绝？是否不含密码/票据？

### 数据与一致性
- [ ] 池记录的 `id/fs_uuid/mount_path/name` 是否仍然分离？
- [ ] 设备消失是否只改状态，不自动改写成员列表？
- [ ] 删除管理记录/卸载/销毁是否仍是三个独立操作？
- [ ] 任务是否按 target 互斥，重启是否标 `interrupted` 而非自动重试？
- [ ] 升级前是否仍有 `VACUUM INTO` 备份？

### 文件
- [ ] 上传是否同目录临时文件 + 原子 rename，失败是否清理？
- [ ] 下载是否流式，不把整个文件读进内存？
- [ ] 删除是否进回收站并写恢复元数据？
- [ ] 回收站是否与池同盘（rename 而非 copy）？

### 前端与 API
- [ ] 所有页面是否只通过 `/api/v1`，没有绕过 Core？
- [ ] 后端未实现的页面是否明确显示“后端未实现”，而不是伪造数据？
- [ ] 高危按钮是否先 `requestReauth`，成功后自动带 `X-Ovonas-Ticket`？
- [ ] 深色/浅色主题是否都使用同一套 CSS 变量，没有硬编码颜色？

### 部署
- [ ] Core 是否以 `nas` 运行且能力集为空？
- [ ] Helper 是否以 root 运行，socket 是否 `nas:nas 0600`？
- [ ] `ProtectSystem`/`ReadWritePaths` 是否与存储池布局一致？
- [ ] 严格模式 `pool_root` 与 systemd drop-in 是否同步？

---

## 14. 参考

- 规格：[`../ovonas.md`](../ovonas.md)
- 架构审查：[`架构骨架审查.md`](架构骨架审查.md)
- ADR：[`adr/README.md`](adr/README.md)
- 部署：[`../deploy/README.md`](../deploy/README.md)
- 文件 API：[`adr/0019-file-api.md`](adr/0019-file-api.md)
- 安全审计：[`security-audit-2026-12-16.md`](security-audit-2026-12-16.md)
