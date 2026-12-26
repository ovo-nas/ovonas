# ovoNAS — Project Specification

> 架构骨架审查与待决清单见 `docs/架构骨架审查.md`。
>
> **运行时更新（2026-12-20）**：容器运行时已全面转向**用户态（rootless）Podman**，不再依赖 Docker Engine/Daemon；每个 ovoNAS 用户映射到自己的 Linux 账号运行用户态容器，容器/镜像管理票据化。详见 ADR-0022、`README.md` 与 `docs/architecture.md`。下文涉及 Docker 的历史描述按此更新解释。

**项目定位：** Community-driven Open Source Linux NAS Management Suite

**项目理念：** Open source, secure, community-driven.

**主要技术栈：** Rust

**目标平台：** 现有 Linux 发行版，不发行独立操作系统。

---

# 1. 项目概述

ovoNAS 是一套社区驱动的开源 Linux NAS 管理套件。

通过统一的 API 和管理界面，为 Linux NAS 提供存储、用户、网络、文件共享、系统监控、任务管理及扩展应用管理能力。

项目不重新实现 Linux 已有的成熟基础设施，而是通过统一接口管理和协调它们。

## 核心设计原则

1. 开源、透明、社区驱动。
2. 核心服务不依赖任何容器运行时。
3. 不擅自修改、转换或迁移用户数据。
4. 不自动接管宿主机软件包管理。
5. 默认安全，但保留高级用户的控制权。
6. 尽可能复用 Linux 原生机制和成熟工具。
7. 所有危险操作必须明确目标、展示影响并获得确认。
8. Web UI、CLI 和其他客户端共用同一套业务 API。
9. 不隐藏底层配置，允许用户查看和编辑原始配置。

---

# 2. 总体架构

## 2.1 核心组件

### ovoNAS Core

- Rust 编写。
- 使用专用非特权 Linux 用户 `nas` 运行。
- 提供统一 API。
- 管理 Web UI。
- 处理用户身份与权限。
- 管理系统状态。
- 管理任务。
- 管理存储、网络、共享服务等模块。
- 管理扩展应用的生命周期。
- 不直接持有 root 权限。

### Root Helper

独立运行的 root 特权服务。

- 由 systemd 以 root 身份启动。
- 通过 Unix Domain Socket 与 Core 通信。
- 只接受结构化 RPC 请求。
- 不提供任意 Shell 执行接口。
- 负责执行受控的系统级操作。
- 独立检查操作参数和安全限制。
- 执行危险操作前重新检查设备状态。
- 记录关键操作的审计日志。

建议通信地址：

`/run/ovonas/helper.sock`

Root Helper 应使用 Unix Socket 权限和 `SO_PEERCRED` 等机制验证连接进程身份。

注意：Core 传来的管理员身份信息不能直接当作独立认证凭据。Web 管理员认证由 Core 负责，真正需要二次认证的操作还需要独立设计授权机制。

**已定（2026-12-09）**：二次认证采用 sudo 密码直接校验。Core 只转发密码（不保存、不写日志、用完即零化），由 Root Helper 用 PAM service `ovonas` 校验；校验通过后 Helper 在自己进程内生成一次性授权（绑定操作类型、目标稳定标识、操作摘要、约 120 秒 TTL、nonce），高危 RPC 必须携带该授权且消费后立即失效。配置 NOPASSWD sudo 的用户也必须输入密码。

**已定**：Helper socket 由 systemd socket activation 创建（`SocketUser=nas`、`SocketMode=0600`）。沙箱默认宽松以允许任意挂载点（关闭 `ProtectSystem` / `ProtectHome`，保留 `NoNewPrivileges`、`PrivateTmp`、`RestrictAddressFamilies=AF_UNIX` 等）；可选严格模式要求所有存储池位于固定 `pool_root`，由安装脚本生成 `ReadWritePaths` 并开启 `ProtectSystem=strict`。

### Task Manager

负责长时间运行的操作：

- 存储池创建与删除。
- 磁盘清空。
- 文件系统检查。
- 容器运行时/用户态 Podman 相关任务（不自动安装宿主机软件包）。
- 系统服务配置。
- 扩展应用部署和更新。

要求：

- 异步执行。
- 支持进度报告。
- 支持结构化错误。
- 浏览器关闭后任务仍可继续。
- 重新登录后可以查看任务状态。
- 关键操作保留审计记录。

**已定**：任务状态持久化到 SQLite，状态机为 `queued → running → succeeded | failed | cancelled | interrupted`；Core 重启后把残留的 `running` 标记为 `interrupted`，**不自动重试任何危险操作**。同一目标设备上的存储操作互斥排队；危险任务绑定 `audit_id`，浏览器关闭不影响执行。

---

# 3. 用户与权限管理

## 3.1 管理员

管理员身份与实际 Linux sudo 用户关联。

- 不创建一套完全独立的 Linux 管理员身份。
- 不在 Core 中保存 root 或 sudo 密码。
- 管理员通过 ovoNAS 登录后获得管理权限。
- 高风险操作必须重新认证（见 §21.1 的 sudo 密码校验流程）。

密码哈希使用 Argon2id；会话 8 小时绝对过期、30 分钟闲置过期；登录失败 5 次锁定 15 分钟。

## 3.2 普通用户

由 ovoNAS 管理自己的用户身份。

支持：

- 创建用户。
- 删除用户。
- 修改用户资料。
- 设置权限。
- 设置共享访问权限。
- 用户组管理。
- Linux UID/GID 映射。

根据 SMB/NFS 等服务的需求，将 ovoNAS 用户映射到宿主机 UID/GID。

## 3.3 权限模型

建议采用 RBAC：

- Administrator
- Operator
- User
- ReadOnly

v1 权限矩阵（是 = 允许，部分 = 限本作用域）：

| 资源/动作 | Administrator | Operator | User | ReadOnly |
|---|---|---|---|---|
| 查看系统状态/监控 | 是 | 是 | 是 | 是 |
| 用户与共享管理 | 是 | 部分 | 否 | 否 |
| 存储池只读查看 | 是 | 是 | 是 | 是 |
| 存储池创建/删除/清空 | 是（+重新认证） | 否 | 否 | 否 |
| 挂载/卸载 | 是 | 是 | 否 | 否 |
| 共享服务配置 | 是 | 是 | 否 | 否 |
| 应用安装/更新/卸载 | 是 | 是 | 否 | 否 |
| 查看/编辑原始配置 | 是 | 只读 | 否 | 否 |
| 审计日志 | 是 | 只读 | 否 | 否 |

---

# 4. 存储管理

存储是 ovoNAS 的核心功能之一。

## 4.1 文件系统支持

第一阶段只支持：

- ext4
- Btrfs

不支持 XFS、ZFS。

不提供 ext4 与 Btrfs 之间的文件系统转换。

## 4.2 统一存储池模型

无论一块磁盘还是多块磁盘，在 ovoNAS 中统一称为 Storage Pool。

存储池是统一的存储管理对象，不等同于 RAID。

### ext4

- 仅支持单设备存储池。
- 创建文件系统。
- 检查文件系统。
- 容量统计。
- UUID 管理。
- 挂载与卸载。
- 自动挂载配置。

### Btrfs

支持：

- 单设备存储池。
- 多设备存储池。
- 子卷管理。
- 快照管理。
- Scrub。
- Balance。
- 压缩配置。
- 多设备管理。
- Data Profile。
- Metadata Profile。
- 容量统计。
- 文件系统状态。

## 4.3 Btrfs RAID

第一阶段采用 Btrfs 原生多设备能力。

计划支持：

- Single
- RAID0
- RAID1
- RAID1C3
- RAID1C4
- RAID10

RAID5/6 第一阶段禁用，等待上游稳定性得到充分确认。

Linux MD RAID 暂不支持。

硬件 RAID 暂不提供管理功能。

Data Profile 和 Metadata Profile 分开管理，不能简单将它们合并成一个 RAID 选项。

RAID 不是备份，必须明确向用户说明。

## 4.4 存储池创建

创建流程：

1. 输入存储池名称。
2. 选择磁盘。
3. 选择文件系统。
4. 选择存储方式。
5. 配置挂载位置。
6. 展示完整操作计划。
7. 用户确认。
8. 执行创建。
9. 验证结果。

存储池名称由用户自定义。

内部使用 UUID 作为稳定标识，名称与底层 UUID 分离。

挂载路径与存储池名称分离，避免改名影响其他服务。

## 4.5 存储操作边界

允许：

- 创建存储池。
- 删除存储池。
- 磁盘清空。
- 创建文件系统。
- 挂载。
- 卸载。
- 查询状态。

不提供：

- 文件系统转换。
- 自动数据迁移。
- 自动重组存储。
- 不透明的数据格式转换。
- 自动接管已有磁盘布局。
- 模糊的一键修复存储操作。

删除存储池、卸载存储池、销毁文件系统必须是不同的操作。

删除 ovoNAS 管理记录不等于删除用户数据。

## 4.6 系统磁盘保护

采用三级保护：

**普通数据盘**

正常使用。

**可能包含系统数据的磁盘**

- 自动锁定。
- 展示锁定原因。
- 用户可以手动解锁。
- 解锁后仍需要单独确认具体操作。
- 解锁状态仅对当前操作有效。

**主系统磁盘**

完全保护：

- 不允许通过 ovoNAS 清空。
- 不允许创建存储池。
- 不允许删除分区。
- 不允许格式化。
- 不允许修改文件系统布局。
- 不允许执行破坏性操作。
- 不提供软件解锁入口。

允许只读查看设备、分区、文件系统、容量和 SMART 信息。

保护逻辑必须在 Root Helper 中独立实施，不能仅依赖前端或 Core。

设备用途无法确定时，默认锁定。

## 4.7 存储安全机制

- 操作前扫描设备。
- 使用稳定设备标识，不能只依赖 `/dev/sdX`。
- 检查挂载状态。
- 检查设备依赖关系。
- 检查 LVM、LUKS、Device Mapper 等关系。
- 显示型号、序列号和容量。
- 危险操作展示明确目标。
- 执行前重新验证设备身份和状态。
- 记录操作计划和执行结果。

---

# 5. 文件管理

文件浏览器属于 Core 原生功能，不依赖 Docker。

功能：

- 浏览目录。
- 上传文件。
- 下载文件。
- 创建目录。
- 删除文件。
- 重命名。
- 移动文件。
- 复制文件。
- 查看文件属性。
- 管理文件权限。

安全要求：

- 路径访问边界检查。
- 符号链接检查。
- UID/GID 权限检查。
- 防止路径穿越。
- 并发文件操作处理。
- 大文件操作异步化。

文件浏览器不能成为任意访问宿主机文件的入口。

用户通过目录组织数据，存储池负责提供底层存储资源。

---

# 6. 文件共享与网络服务

## 6.1 SMB

复用发行版 Samba。

ovoNAS 负责：

- 配置生成与管理。
- 服务启动、停止、重启。
- 共享目录管理。
- 用户映射。
- 访问权限。
- 服务状态监控。

## 6.2 NFS（已移除）

2026-12-27 文件共享精简后已移除 NFS，仅保留 SMB / WebDAV / FTP。

负责：

- 导出目录管理。
- 客户端访问规则。
- 服务生命周期。
- 状态监控。

## 6.3 WebDAV

可以由 ovoNAS Core 自己实现 Rust 服务。

## 6.4 网络管理

规划支持：

- 网络接口信息。
- IP 地址查看。
- 网关与 DNS 信息。
- 网络连接状态。
- 网络配置管理。
- 服务端口管理。

网络配置修改必须避免误操作导致管理员失去远程访问能力。

---

# 7. 扩展应用系统

## 7.1 核心原则

所有第三方扩展应用通过容器运行。

非容器应用仅限：

- ovoNAS 核心组件。
- 宿主机基础服务。
- 系统原生依赖。

不开发完整 Native App Manager。

## 7.2 Runtime Provider

运行时采用固定边界（2026-12-20 更新，ADR-0022）：

- **用户态（rootless）Podman**：唯一内置容器运行时；每个 ovoNAS 用户映射到自己的宿主机 Linux 账号，Helper 通过 `setpriv --init-groups` 以该用户执行固定模板的 Podman 命令。
- **无守护进程/Docker Socket**：不依赖 Docker Engine/Daemon，不使用 rootful Podman；按 UID 隔离存储与运行时目录，Helper 自动补齐 `/etc/subuid`、`/etc/subgid` 范围。
- **Compose 兼容格式**：Catalog 继续使用 OCI/Compose 格式；安全子集部署器待补（应用商店安装接口当前明确返回未开放）。
- 其他运行时：后续通过独立 Provider 评估，不在核心引入 Docker 依赖。

ovoNAS Core 不依赖容器运行时。

没有 Podman 时：

- 存储功能正常。
- 用户管理正常。
- 文件管理正常。
- SMB/NFS 正常。
- Web/API 正常。
- 扩展应用功能不可用，并提示缺少运行时。

## 7.3 Podman 用户态容器管理（2026-12-20 更新）

- 每个 ovoNAS 用户映射到宿主机 Linux 账号；容器运行时以该用户的 rootless Podman 执行（Helper 使用 `setpriv --init-groups` 切换身份，存储/`XDG_RUNTIME_DIR` 按 UID 隔离）。
- 依赖：`podman`、`uidmap`、`crun`，可选 `podman-compose`；`setpriv`（util-linux）用于切换用户。安装脚本不自动安装任何包，依赖检查给出各发行版安装提示。
- 状态探测：`podman version`、`podman info`（必须 rootless=`true`）、`podman ps -a --format json`、`podman images --format json`、`podman logs --tail 200 <id>`；无守护进程 socket。
- 管理操作：启动/停止/重启/删除容器、删除镜像；只允许固定 Podman 模板，不接受任意参数，不提供 exec/`--privileged`。
- 安全约束：变更操作必须绑定动作与对象 ID 的 `OperationKind` 票据（`container.start/stop/restart/remove`、`image.remove`）；容器只有带 `ovonas.managed=true` 标签才允许变更，并校验当前状态；外部容器只读展示。
- 每个用户第一次访问时由 root Helper 自动分配并原子写入 `/etc/subuid`、`/etc/subgid` 的 65536 从属 ID 区间（保留已有条目、检测重叠、拒绝符号链接）。
- 删除 ovoNAS 用户前 Helper 清理该用户的用户态容器并删除该 UID 的运行时状态，避免 UID 复用继承旧容器。
- Helper systemd 需允许 setuid `newuidmap/newgidmap`（`NoNewPrivileges=no`）及 `seccomp sethostname setdomainname` 系统调用；不再把 Core 用户加入 docker 组，也不向任何进程开放 Docker/Podman socket。
- 应用商店已通过本地 Catalog 安全 Compose 子集支持安装/更新/卸载（ADR-0024）；Git 多仓库拉取、GPG commit 验签、变量展开与本地 Override 仍是后续能力。

## 7.4 应用安全

默认：

- 最小权限。
- 非 root 容器用户（应用支持时）。
- 默认 Seccomp。
- AppArmor/SELinux（系统支持时）。
- 最小 Capabilities。
- 只读根文件系统（应用支持时）。
- 明确的宿主机挂载。
- 资源限制。

风险预检：

- privileged。
- host network。
- host PID。
- cap_add。
- security_opt。
- 设备映射。
- Docker/Podman Socket 映射（`docker.sock` / `podman.sock`）。
- 宿主机目录挂载。
- 关闭隔离的配置。

检查最终 Compose 配置、变量展开、`.env` 和多文件组合。

管理员可以修改权限配置，但必须清晰展示风险。

---

# 8. Git-based Compose Catalog

应用商店采用 Git 仓库形式。

不重新发明应用运行描述语言。

Compose YAML 是实际部署定义。

ovoNAS 元数据只负责应用展示和用户配置界面。

## 8.1 仓库结构

建议：

```text
ovonas-apps/
├── catalog.json
├── categories.json
├── media/
│   ├── jellyfin/
│   │   ├── app.yaml
│   │   ├── compose.yaml
│   │   ├── icon.png
│   │   └── README.md
│   └── immich/
├── download/
│   └── qbittorrent/
└── synchronization/
    └── syncthing/
```

## 8.2 应用元数据

规划字段：

- id
- name
- description
- version
- category
- metadata.website
- metadata.documentation
- metadata.repository
- deployment.compose
- requirements.runtime
- requirements.architecture
- maintainer.name

可以增加 UI 配置元数据，例如：

- 存储路径。
- 端口。
- UID/GID。
- 环境变量。

但不能创建一套与 Compose 竞争的 DSL。

## 8.3 多仓库支持

支持：

- 官方仓库。
- 社区仓库。
- 用户自定义仓库。

用户可以：

- 添加仓库。
- 删除仓库。
- 启用/禁用仓库。
- 更新仓库。
- 查看提交版本。
- 设置优先级。
- 设置信任状态。

GitHub 仓库内容默认不可信。

下载时固定 Git Commit，避免预览和实际部署内容不一致。

未来可增加仓库签名和信任等级。

## 8.4 应用部署流程

1. 获取 Catalog 索引。
2. 选择应用。
3. 检查运行时要求。
4. 固定仓库 Commit。
5. 下载 Compose 文件。
6. 收集用户配置。
7. 生成最终 Compose。
8. 展示完整配置。
9. 展示安全风险。
10. 用户确认。
11. Runtime Provider 部署。
12. 登记应用状态。

保留原始 Compose 编辑能力。

## 8.5 应用更新与删除

每个应用保存：

- 来源仓库。
- Commit。
- 应用版本。
- 原始模板。
- 最终 Compose。
- 用户 Override。
- `.env`。
- 运行状态。

用户手动修改过的 Compose 不能被仓库更新直接覆盖。

升级前展示 Diff，必要时采用三方合并。

卸载默认只删除容器和 ovoNAS 管理配置。

持久化数据单独保留，清理必须再次确认。

ovoNAS 不接管用户自行创建的外部 Compose 项目。

---

# 9. CLI

提供统一 CLI：`ovocli`

可以提供独立入口或软链接：

- ovosearch
- ovoinfo
- ovoinstall
- ovolist
- ovoupdate
- ovoremove
- ovostart
- ovostop
- ovorestart
- ovologs
- ovosource

也可以统一使用：

```bash
ovocli install jellyfin
ovocli update jellyfin
ovocli remove jellyfin
ovocli list
ovocli logs jellyfin
```

CLI 和 Web UI 必须共用同一个业务后端。

CLI 不得绕过 Core / Root Helper 的安全规则。

`ovoinstall` 安装的是应用定义和运行配置，不是宿主机原生软件包。

---

# 10. Dependency Checker

ovoNAS 不接管宿主机包管理器。

负责检测、报告和验证依赖。

分层检查：

1. Package
2. Binary
3. Version
4. Service
5. Capability

依赖分级：

- Required
- Optional
- Recommended
- Conflict

缺少组件时：

- 明确提示。
- 展示影响的功能。
- 提供发行版安装命令。
- 不自动安装软件包。

支持展示：

- Arch：pacman
- Debian/Ubuntu：apt
- Fedora：dnf
- openSUSE：zypper
- Alpine：apk

典型依赖：

| 功能      | 依赖               |
| ------- | ---------------- |
| ext4    | e2fsprogs        |
| Btrfs   | btrfs-progs      |
| 设备管理    | util-linux       |
| SMART   | smartmontools    |
| SMB     | Samba            |
| NFS     | NFS Server Tools |
| Podman  | Podman + crun + uidmap |
| Compose（可选） | podman-compose |
| 用户态切换 | util-linux (`setpriv`) |

依赖缺失不应导致整个 Core 无法启动，只禁用相关功能。

---

# 11. 系统更新

更新分为三类，互相独立。

## Linux 系统更新

交给发行版包管理器。

ovoNAS 负责：

- 检查更新。
- 展示更新信息。
- 展示执行命令。
- 检测当前运行内核和已安装内核是否一致。
- 提示是否需要重启。

第一阶段不自动执行系统包更新。

不擅自修改 Bootloader、EFI 或启动分区。

## ovoNAS 自身更新

独立发布：

- Core。
- CLI。
- Root Helper。
- Web UI。

通过 GitHub Releases 发布架构对应二进制、Web 静态资源、版本信息、SHA256 和数字签名。

更新前备份配置。

考虑数据库迁移兼容性和回滚。

## 扩展应用更新

通过 Runtime Provider 管理。

更新前：

- 检查 Catalog 变化。
- 对比用户 Compose。
- 展示 Diff。
- 展示风险。
- 备份必要配置。
- 拉取镜像。
- 执行更新。
- 健康检查。

---

# 12. Web UI 与 HTTPS

## 12.1 Web 服务

建议默认：

- TCP 80：HTTP 跳转 HTTPS。
- TCP 443：HTTPS 管理界面和 API。

允许自定义端口。

HTTP 下不提供认证凭据传输和管理 API。

## 12.2 本地 CA

初始化时：

1. 生成本地 CA。
2. 保护 CA 私钥。
3. 签发服务器证书。
4. 证书 SAN 包含稳定主机名。
5. 提供 CA 证书下载。

推荐使用稳定 mDNS 主机名，例如：

`ovonas.local`

DHCP IP 变化不应该导致 CA 变化。

主机名变化时重新签发服务器证书。

支持：

- 用户导入证书。
- ACME。
- DNS-01。
- 反向代理终止 TLS。

反向代理必须显式配置可信代理，不无条件信任转发头。

---

# 13. 系统监控

规划提供：

- CPU 使用率。
- 内存使用率。
- 磁盘容量。
- 存储池状态。
- SMART 状态。
- 网络流量。
- 系统运行时间。
- 系统负载。
- 服务运行状态。
- Podman 用户态运行状态。
- 容器/应用运行状态。

监控功能应尽量使用 Linux 原生信息接口。

---

# 14. 安装与初始化

安装脚本负责：

- 检查系统架构。
- 检查发行版环境。
- 创建 `nas` 专用用户。
- 安装 ovoNAS 文件。
- 配置 systemd 服务。
- 安装 Root Helper。
- 设置 Socket 权限。
- 创建必要目录。
- 启动 Core。

不自动安装所有可选依赖。

不自动安装 Podman/uidmap/crun。

初始化向导负责：

1. 系统环境自检。
2. 创建或关联管理员。
3. 初始化认证配置。
4. 设置网络访问方式。
5. 初始化 HTTPS。
6. 检查存储设备。
7. 检查可选 Podman 用户态运行时。
8. 展示系统状态。

---

# 15. 目录规划

建议：

```text
/etc/ovonas/
    config.toml
    certificates/
    catalogs/

/var/lib/ovonas/
    database/
    apps/
    catalog/
    backups/
    tasks/

/var/log/ovonas/
    core.log
    helper.log
    audit.log/

/run/ovonas/
    helper.sock

/usr/bin/
    ovocli
    ovosearch
    ovoinstall

/usr/lib/ovonas/
    core
    root-helper
    web/
```

扩展应用数据与应用定义分离。

例如：

```text
/var/lib/ovonas/apps/jellyfin/
    compose.yaml
    .env
    app.yaml
    overrides/
    state.json

/srv/ovonas-data/jellyfin/
    config/
    cache/
```

具体目录布局在实现阶段结合发行版 FHS 规范再确认。

---

# 16. Rust 模块结构（已定）

第一阶段收缩为 7 个 crate，避免过早碎片化；后续确实需要跨进程复用时再拆。

**仓库形态（2026-12-09 修订，ADR-0018）**：ovoNAS 由多个独立仓库组成，
统一放在 GitHub 组织 `ovo-nas` 下；超项目只负责组合、文档与部署：

```text
ovo-nas/ovonas                 # 超项目：docs、deploy、workspace 清单、.gitmodules
├── crates/
│   ├── ovonas-common/         # 子模块：共享类型、错误模型、配置、RPC 消息
│   ├── ovonas-rpc/            # 子模块：Unix socket、SO_PEERCRED、帧、PAM 转发、票据
│   ├── ovonas-pam/            # 子模块：PAM service 密码校验（仅 Helper 使用）
│   ├── ovonas-core/           # 子模块：API server、会话、业务编排、Task Manager
│   ├── ovonas-helper/         # 子模块：白名单 RPC、设备安全策略、文件访问、审计
│   ├── ovonas-cli/            # 子模块：ovocli，只通过 Core API 访问业务
│   └── ovonas-storage/        # 子模块：设备/文件系统/挂载的纯逻辑
├── web/                       # 子模块 ovonas-web：React + TypeScript + Vite
├── deploy/                    # systemd units、tmpfiles.d、安装脚本
├── docs/                      # 架构审查与 ADR
└── ovonas.md                  # 本规格
```

- 每个子仓库自包含（不继承 workspace 配置），内部依赖用并列目录的
  `path = "../ovonas-common"`；跨仓库版本以 Git tag（`v0.1.0` 起）对齐。
- 超项目的 `cargo build --workspace` 仅用于本地一次性构建，不是发布物；
  发布产物由各子仓库自己的 CI 生成。
- 子模块指针更新单独提交，用于记录"集成验证对应哪一版部件"。

依赖规则：`common` 不依赖业务 crate；`pam` 只依赖 `rpc` 的校验契约与 `common` 的类型，不依赖 `core`；`helper` 不依赖 `core`；Core 不直接执行特权命令（一律经 `rpc` → `helper`）；`cli` 只依赖 `common` 与 HTTP 客户端；业务模块不反向依赖 `core`（用 trait 注入能力，避免循环依赖）；`storage` 是纯逻辑，Core 与 Helper 都可复用，但它不执行命令。

原有的 `app/`、`Core/`、`Helper/` 空目录废弃，改用上述布局。

存储模块建议：

```text
storage/
├── device/
│   ├── discovery.rs
│   ├── partition.rs
│   └── smart.rs
├── filesystem/
│   ├── common.rs
│   ├── ext4/
│   └── btrfs/
├── mount/
├── pool/
└── safety/
```

Core 与 Root Helper 之间使用共享 RPC 协议定义，避免两边接口不一致。

**已定**：RPC 用 JSON + serde 的 tagged enum，带版本字段的 envelope，Unix socket 上长度前缀分帧（单帧上限 1 MiB，大文件走独立通道）；消息为固定白名单，不做动态派发；收到未知变体时忽略并记审计。

**已定**：对外 API 为 REST/JSON，由 utoipa 从代码生成 OpenAPI；路径版本 `/api/v1/`，破坏性变更才升主版本、旧版本保留一个发布周期；错误用 `application/problem+json` 且带稳定机器码（如 `storage.device_busy`、`auth.reauth_required`）；任务进度用 SSE，文件下载用分块响应；Web 会话用 Cookie（HttpOnly + Secure + SameSite=Lax）+ CSRF token。

---

# 17. 第一阶段开发范围（MVP，2026-12-09 修订）

优先实现能够真正运行的 NAS 核心，而不是先做应用商店。

## P0：基础框架（2026-12-09 修订）

每项都要有可验证的验收标准，详见 `docs/架构骨架审查.md` 第 4 节。

- [ ] Cargo workspace + CI（`fmt --check`、`clippy -D warnings`、单元/集成测试骨架），x86_64/aarch64 双架构
- [ ] `common`：配置结构、错误模型、RPC 消息、任务与审计类型
- [ ] `rpc`：Unix socket + `SO_PEERCRED` + JSON 帧 + PAM 密码转发与一次性授权校验
- [ ] `helper`：白名单 RPC（先只有 `Ping` / `GetSystemInfo`），审计日志
- [ ] `core`：加载 `config.toml`，连接 Helper，`/api/health`、`/api/system/info`
- [ ] 会话与 RBAC 中间件骨架（先只有 Administrator + ReadOnly 两个角色）
- [ ] Task Manager：SQLite 持久化状态机 + 进度 + 结构化错误 + 重启恢复
- [ ] SQLite 迁移框架与升级前备份钩子
- [ ] 审计事件模型与写入（Core 与 Helper 双写，事件 ID 统一）
- [ ] Web UI 最小闭环：静态托管 + 登录页 + 系统信息页（不做完整界面）
- [ ] systemd units + socket activation + tmpfiles.d + 安装目录骨架（Debian 优先，容器测试）
- [ ] `docs/adr/`：把 §21 的决策逐条落成 ADR 文件

验收标准：Core 以 `nas` 用户运行；Helper 以 root 运行；非 `nas` 进程连接 socket 被拒绝；伪造/过期/目标不符的授权被拒绝；NOPASSWD 用户不能绕过重新认证；重启后能看到之前的任务状态；所有请求有审计记录。

## P1：基础管理

- [ ] 管理员认证。
- [ ] 普通用户管理。
- [ ] RBAC。
- [ ] Dependency Checker。
- [ ] 系统监控。
- [ ] 网络信息。
- [ ] 服务状态管理。

## P2：存储系统

- [ ] 磁盘识别。
- [ ] 分区识别。
- [ ] 系统盘检测。
- [ ] 系统盘硬保护。
- [ ] 手动解锁机制。
- [ ] 磁盘清空。
- [ ] ext4 存储池。
- [ ] Btrfs 单盘存储池。
- [ ] Btrfs 多设备存储池。
- [ ] Btrfs RAID Profile。
- [ ] 挂载管理。
- [ ] 容量统计。
- [ ] Btrfs 子卷。
- [ ] Btrfs 快照。
- [ ] Scrub。
- [ ] Balance。

## P3：NAS 基础服务

- [x] 文件浏览器（P3，2026-12-11）。
- [x] 文件上传下载（分块 RPC，ADR-0019）。
- [x] Samba 管理（v1：include 生成 + reload；Samba 密码代管待补）。
- [x] ~~NFS 管理~~（2026-12-27 已移除）。
- [x] WebDAV（Basic Auth + Helper 文件后端）。
- [x] FTP（Basic Auth + Helper 文件后端）。
- [x] 用户与共享权限映射：用户 UUID 独立目录 + 系统权限隔离；共享不再配置共享级 ACL。

## P4：应用生态

- [x] Podman 用户态状态探测（版本/rootless/存储路径）。
- [x] 容器管理（列表/日志/启停重启删除，托管标签 + 票据）。
- [x] 镜像管理（列表/删除，票据）。
- [x] podman-compose 检测（`--version` 探测；部署待补）。
- [ ] Podman 自动安装管理（保持由宿主机包管理器完成）。
- [x] Catalog Resolver（本地目录 v1）。
- [ ] Git-based Compose Catalog。
- [ ] 应用安装（Compose 执行器待补）。
- [ ] 应用更新。
- [ ] 应用卸载。
- [ ] CLI。

## P5：完善与发布

- [ ] ovoNAS Updater。
- [ ] HTTPS 本地 CA。
- [ ] 备份与恢复配置。
- [ ] 完整审计。
- [ ] 多发行版适配。
- [ ] 安全测试。
- [ ] 文档。
- [ ] 安装脚本。
- [ ] GitHub Releases。

---

# 18. 暂不纳入第一阶段的功能

- Linux MD RAID。
- 硬件 RAID 管理。
- XFS。
- ZFS。
- ext4 与 Btrfs 文件系统转换。
- 自动数据迁移。
- 自动存储重组。
- 原生第三方应用管理器。
- 强制容器运行时依赖（无 Podman 时仅影响容器功能）。
- 自动接管宿主机包管理器。
- 自动执行 Linux 系统更新。
- rootful Docker/Podman 兼容层与容器编排高级特性（Compose 安全子集部署后续补充）。
- 移动端和桌面端专用客户端。

---

# 19. 设计事项（已确定）

以下事项原为待定，已于 2026-12-09 全部确定。理由与备选方案见 `docs/架构骨架审查.md` 第 3 节。

| 项 | 决定 |
|---|---|
| 1 数据库 | SQLite + sqlx，迁移号内置，升级前备份 db 文件 |
| 2 API | REST/JSON + utoipa 生成 OpenAPI；`/api/v1`；problem+json 稳定错误码；Cookie+CSRF；SSE 进度 |
| 3 前端 | React + TypeScript + Vite + TanStack Query，静态资源随 Core 发布 |
| 4 RPC | JSON + serde tagged enum + 版本 envelope + 长度前缀帧（上限 1 MiB）；未知变体忽略并记审计 |
| 5 二次认证 | sudo 密码经 Core 转发，Helper 用 PAM `ovonas` 校验并生成一次性授权；NOPASSWD 用户也必须输入密码 |
| 6 Helper 沙箱 | 任意挂载点，默认宽松；可选严格模式（固定 `pool_root` + 静态 `ReadWritePaths`） |
| 7 文件并发/回收站 | 路径粒度锁 + `*at` + etag；每池 `.ovonas-trash/<uid>/`，30 天、上限 5%；永久删除需二次认证 |
| 8 网络配置 | 已实现 commit-confirm + 120 秒未确认回滚（ADR-0025）；支持 MTU、IPv4/IPv6、网关/多网关、DNS DoT/DoH、性能模式 |
| 9 Btrfs 容量 | 展示 `btrfs filesystem usage` 原始数据 + 标注"估算"的 profile 预测，副本数不足不显示 |
| 10 池删除/释放 | 卸载 / 删管理记录 / 销毁三分；清空支持 `wipefs` 签名擦除 + 可选完全清零（高危） |
| 11 Catalog Schema | 最小 `app.yaml` + `schema_version: 1`，v1 不渲染 `ui:` 表单，未知字段忽略 |
| 12 仓库信任 | v1 强制 GPG commit 验签；信任根随 Core 分发，社区密钥显式导入并确认指纹；固定 commit + 风险预检 + 禁执行脚本 |
| 13 备份恢复 | UI + CLI 双入口，Web 恢复按高危操作；范围为管理状态，不含用户数据；`VACUUM INTO` + 归档 |
| 14 多发行版 | Debian 优先 + 本地容器测试；能力探测通用，`/etc/os-release` 仅生成安装命令；缺依赖只禁用功能 |
| 15 CPU 架构 | x86_64 + aarch64，CI 双架构矩阵，SHA256 + GPG 签名；发布签名密钥与 catalog 密钥分开 |

---

# 20. 项目核心原则总结

ovoNAS 不应该成为一个替用户做所有决定的黑箱。

它应该是一个透明、可控、可审计的 Linux NAS 管理平台。

- Linux 管理系统基础设施。
- ovoNAS 管理 NAS 业务与资源。
- Root Helper 执行受控的特权操作。
- 容器运行时负责扩展应用。
- Git Catalog 提供社区应用定义。
- 用户始终保留对底层数据和配置的控制权。

**不擅自转换数据，不隐式销毁数据，不绕过用户授权。**

这是 ovoNAS 最重要的设计原则。

---

# 21. 已确定的架构契约（2026-12-09）

本章汇总散落在各章的"已定"条款，便于实现时集中查阅；详细论证见 `docs/架构骨架审查.md`。

## 21.1 授权与会话

- Web 管理员登录后由 Core 维护会话（Cookie + CSRF）；CLI **每次调用都提示输入 sudo 密码**，不落地任何长期凭据（自动化/cron 场景暂不支持）。
- 高危操作：Core 只转发密码（不保存、不写日志、用完零化），Helper 用 PAM service `ovonas` 校验，通过后 Helper 内部生成一次性授权（操作类型 + 目标稳定标识 + 操作摘要 + TTL ≈120 秒 + nonce），消费后失效。NOPASSWD 用户也不豁免。
- 高危操作包括但不限于：创建/删除存储池、磁盘清空、销毁文件系统、Btrfs device add/remove、挂载/卸载、应用安装/更新/卸载、Web 恢复、永久删除文件。

## 21.2 文件访问

- **所有用户文件访问经 Helper**：Core 只传"用户 + 逻辑路径 + 操作"，Helper 校验用户映射后在受限目录 fd 内以目标 UID/GID 执行（`openat` + `*at`，逐级符号链接检查）。Core 永远不以目标用户身份访问用户数据。
- 文件浏览器、下载上传、WebDAV、CLI 的文件操作共用这一抽象。
- 并发用路径粒度锁，覆盖写用 etag 检测冲突；删除进每池回收站，30 天后清理，永久删除是高危操作。

## 21.3 存储

- 支持**显式导入**已有 ext4/Btrfs 文件系统或池（用户主动选择，绝不自动接管）；pool 使用稳定 UUID 与成员设备稳定标识（优先 `/dev/disk/by-id`，禁止用 `/dev/sdX` 作授权目标）。
- 磁盘消失标记 `missing`，不自动改写成员列表；UUID 重现只提示确认。
- 系统盘判定来源：根挂载点及其底层块设备（含 LVM/LUKS/DM 上游链）、`/boot`、`/efi`、swap、`fstab`、内核 `root=`；"可能包含系统数据" = 同盘其他分区 + 父设备 + 依赖的 PV；无法判定默认锁定，解锁仅对当前操作有效且 Helper 重新判定。
- Btrfs `device add` / `device remove` 均为高危操作，移除前展示剩余冗余，RAID0/Single 必须警告数据丢失。
- 磁盘清空分两级：`wipefs` 签名擦除（快，数据仍可恢复）+ 可选完全清零（高危，走 Task Manager 进度）。

## 21.4 模块与配置

- 6 个 crate 的 workspace：`common` / `rpc` / `core` / `helper` / `cli` / `storage`；依赖规则见 §16。
- 原始配置可编辑范围：ovoNAS 自己生成的文件（config.toml 管理段、compose、`.env`、override）；Samba/NFS 生成配置、systemd unit、Helper 规则只读。编辑流程：diff → 校验 → 备份 → 应用 → 失败回滚。
- 依赖检查基于 capability 探测，不接管包管理；缺依赖只禁用相关功能并给出该发行版的安装命令。
- 第一阶段网络管理只读；配置修改改为 commit-confirm + 定时回滚。
- 备份范围为管理状态（DB/config/证书/信任密钥/apps 定义），不含用户数据；恢复入口 UI + CLI，Web 恢复按高危操作处理。


---

## 附：Demo 基线实现注记（2026-12-20）

本规格描述产品边界与目标；当前代码为可运行 Demo，已实现：首次安装引导、认证/RBAC、存储池 ext4/Btrfs 全生命周期、设备探测/擦除/整盘写零、成员盘离线自动卸载与告警、文件管理与回收站、跨池后台复制/移动、SMB/WebDAV(PROPPATCH+TLS)/FTP(S)、任务状态机与 SSE、审计筛选分页清空、设置子页（关于/日志/用户/存储）。

与早期条目不同的实现细节：

- Helper 必须共享宿主机 mount namespace；严格池根由 Helper 策略强制，不使用 systemd `ProtectSystem=strict`/`ReadWritePaths`（见 ADR-0010 校正）。
- 普通删除进入回收站无需重新认证；永久删除/清空回收站/批量永久删除需要 `file.purge` 票据；剪切/移动源清理不进回收站。
- Samba 密码已由 Helper 通过 `smbpasswd` 同步。
- WebDAV PROPPATCH 已持久化；FTP/WebDAV TLS 已支持。
- 已全面切换为用户态 Podman：当前登录用户映射的 rootless 命名空间内可看容器/镜像、日志、启停重启删除容器、删除镜像，所有变更需票据且只托管 `ovonas.managed=true` 容器；应用商店 Compose 自动部署/更新/卸载、Podman 自动安装、日志后台归档仍未启用，详见根 `README.md` 的「已知边界」。


### 在线扩容补充（2026-12-18）

已实现 Btrfs 已挂载池向空闲整盘在线添加设备（`storage.btrfs.device_add`）：Core 预检、Helper 独立校验挂载 UUID/Btrfs 类型与目标盘干净状态，任务成功写入 `pool_members`。设备移除、替换与 Balance 仍留待后续。
