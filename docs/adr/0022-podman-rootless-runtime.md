# ADR-0022：用户态（rootless）Podman 作为唯一内置容器运行时

- 状态（Status）：accepted
- 日期（Date）：2026-12-20
- 相关：ADR-0003、ADR-0010、ADR-0014、ADR-0021；`README.md`、`docs/architecture.md`

## Context（背景）

Docker daemon/socket 权限近似 root，且 ovoNAS 已有「Core 非特权 + Root Helper 白名单」边界。此前只读 Docker 探测无法提供真正安全的容器管理；用户要求完全转向 Podman + 用户态并补齐管理功能。

## Decision（决策）

- **运行身份**：每个 ovoNAS 用户映射到宿主机 Linux 账号；Helper 通过固定路径 `/usr/bin/setpriv --reuid --regid --init-groups` 切换到该用户，执行编译期固定模板的 `podman` 命令（rootless），不运行 Docker，也不需要容器守护进程/socket。
- **隔离路径**：`[runtime]` 默认 `/var/lib/ovonas-runtime/<uid>`（0700，`HOME`/`XDG_*`/rootless 存储）与 `/run/ovonas-runtime/<uid>`（0700）；Helper 按需在 `/etc/subuid`、`/etc/subgid` 分配 65536 从属 ID 区间（已有保留、不重叠、原子写入、拒绝符号链接）。
- **API/RPC**：状态/容器/镜像/日志均按当前 `user_id` 解析映射身份；容器启停重启删除与镜像删除是 `OperationKind`（`container.*`、`image.remove`），前端/Common/Helper 共享摘要 `{ action, container_id/image_id }`，票据绑定目标与动作并在 Helper 消费后才执行。
- **托管边界**：仅带 `ovonas.managed=true` 标签的容器允许变更；外部容器只读展示；只接受固定 Podman 模板（version/info/ps/images/logs/start/stop/restart/rm/rmi），拒绝 exec/任意参数/特权模式。
- **生命周期清理**：删除 Linux 用户前 Helper 清理该用户态容器并删除对应 UID 的状态目录，防止 UID 复用。
- **systemd 调整**：Helper unit 设 `NoNewPrivileges=no` 以允许 setuid `newuidmap/newgidmap`，`SystemCallFilter` 增加 `seccomp sethostname setdomainname`；其余挂载命名空间/地址族限制保持。
- **依赖**：宿主机自行安装 `podman`、`uidmap`、`crun`（可选 `podman-compose`）；安装脚本不安装任何包；依赖检查只读提示。

## Consequences（后果）

- 正面：无需 Docker daemon/socket，容器以普通映射用户运行，拿不到 Core `nas` 的 Helper socket/数据库权限；管理与操作可审计、可票据化。
- 正面：保留 OCI 镜像与 Compose 文件格式，为后续安全 Compose 部署子集留接口。
- 负面：需要用户态依赖与 subuid/subgid；容器/镜像按用户隔离，管理员只能管理自己登录用户的命名空间；镜像可能重复。
- 负面：系统级应用若需 <1024 端口或复杂挂载仍需后续策略；应用商店 Compose 部署仍未启用。
- 负面：Helper systemd 的 no-new-privileges 与 seccomp 白名单需随 rootless 需求维护（不能盲删）；删除用户会清理该用户容器/镜像（存储池文件保留），需在 UI 确认中说明。

## Alternatives（替代方案）

1. **继续使用 Docker Engine/Socket**：否决，违背非 root Core 与最小权限边界，socket 等价 root。
2. **Rootful Podman 由 Helper 调用**：仍以 root 运行容器且可触达宿主敏感资源；无法提供用户态隔离，否决为默认。
3. **以 `nas` 服务用户运行 rootless Podman**：容器进程映射为 `nas`，可直接访问 Helper 0600 socket 与数据库，权限越界，否决。
4. **完整 Podman Compose 执行器**：Catalog 为不可信输入，必须先定义严格安全子集与变量展开/挂载白名单；暂缓到后续迭代。

## 参考

- `crates/ovonas-helper/src/runtime.rs`
- `crates/ovonas-helper/src/commands.rs`
- `crates/ovonas-core/src/api/runtime.rs`
- `web/src/pages/ContainersPage.tsx`
- `deploy/systemd/ovonas-helper.service`

## 后续扩展（2026-12-20 迭代）

- 管理页扩展为概览/容器/Compose/本地镜像/镜像仓库/网络六个子页，提供健康统计与实时 CPU/内存/网络图表、容器统计与创建表单、podman-compose 项目生命周期、镜像拉取与 Docker Hub 搜索（Core 固定 host API）、网络管理、加速源/代理/服务开关/自动启动设置。
- 这些变更操作新增 `container.create`、`image.pull`、`compose.manage`、`network.manage`、`runtime.settings` 票据类型，仍由 Helper 独立重建并校验摘要后消费；容器创建/Compose/网络命令使用严格参数校验的白名单模板。
- 用户态命名空间内所有容器均可管理（标记 `ovonas.managed=true` / `ovonas.autostart=true` 仅用于标识托管/自动启动）；`RuntimeSettings` 在 `<state_dir>/prefs/<uid>.json`（root 0600）保存偏好，代理密码不回显；停用服务会停止全部运行中容器并阻断启停/创建/拉取/Compose up；Core 启动后拉起带 `ovonas.autostart=true` 的容器。


## 存储位置选择（2026-12-20 补充）

- 概览服务卡的「存储位置」可打开「选择存储空间」弹窗，列出系统默认存储与全部 ovoNAS 存储空间（容量、文件系统/RAID 配置、挂载状态）；只允许选择已挂载（online）存储空间，挂载点与挂载状态由 Core 与 Helper 双重校验。
- 选中存储池后用户态 Podman 数据位于 `<mount_path>/.ovonas/runtime/<uid>/containers/storage`，通过用户态 `.config/containers/storage.conf`（graphroot + 原存储驱动）指定；池根目录仅必要时补其他用户执行位（不授予读/写/列目录），其余目录为 root 所有 0711、用户 0700。
- 切换时停止当前用户全部容器并等待退出，使用白名单固定模板 `cp -a -- <源> <目标>` 以目标用户身份迁移数据；目标已有数据拒绝覆盖，成功后清理旧副本；切回系统默认时移除 `storage.conf`。
- 所选存储池临时未挂载时，偏好设置与切换接口仍可用（便于切回默认），运行时状态返回明确不可用原因；删除用户会清理其偏好及仍挂载的所选存储池下的运行时目录。

- 加速源设置始终显示并保留 Docker Hub 官方默认源 `docker.io`（不可删除，作为所有自定义加速源失败后的回退）；`registries.conf` 即使未配置自定义加速源也会显式写入官方 `[[registry]] location = "docker.io"` 块。弹窗提供「恢复默认」一键移除全部自定义加速源。
