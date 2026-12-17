# ADR-0010：Helper 沙箱：默认宽松 + 可选严格模式

- 状态（Status）：accepted
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §2.1、§19-6；ADR-0003、ADR-0013

## Context（背景）

Helper 以 root 运行，直觉上应该尽量收紧沙箱（`ProtectSystem=strict`、`ProtectHome=yes`、
最小 `ReadWritePaths`）。但 ovoNAS 的用户可以把存储池挂载到**任意路径**：
`/mnt/xxx`、`/srv/xxx`、甚至已有的 `/home` 子目录。静态的 `ReadWritePaths`
无法预先枚举这些路径，一旦开启严格模式，`mount`/格式化就会以难以理解的
`EROFS`/`EACCES` 失败。

同时，"沙箱"不是主要防线：Helper 的第一道防线是白名单 RPC、目标稳定标识校验、
系统盘保护与二次认证。文件系统沙箱是纵深防御。

## Decision（决策）

提供两档，安装时选择，**默认为宽松**：

**默认（宽松，允许任意挂载点）**

- 关闭 `ProtectSystem` / `ProtectHome`（否则无法访问用户指定的挂载点）；
- 保留：`NoNewPrivileges=yes`、`PrivateTmp=yes`、`ProtectClock`、
  `ProtectKernelTunables`、`ProtectKernelModules`、`ProtectControlGroups`、
  `RestrictAddressFamilies=AF_UNIX`、`RestrictNamespaces`、`LockPersonality`、
  `MemoryDenyWriteExecute`、`SystemCallFilter` 白名单等；
- socket 由 systemd socket activation 创建：`SocketUser=nas`、`SocketMode=0600`。

**严格（可选，固定 `pool_root`）**

- 要求所有存储池位于固定 `pool_root`（`/srv/ovonas-data`）；
- 安装脚本据此生成 `ReadWritePaths=...`，开启 `ProtectSystem=strict`、`ProtectHome=yes`；
- 配置项 `storage.strict_pool_root = true`，Helper 启动时校验所有池都在根内，否则拒绝启动。

两种模式下，`SO_PEERCRED`、白名单与目标复检**都不变**；严格模式只是额外收紧文件系统视图。

## Consequences（后果）

- 正面：默认配置能直接支持"挂到任意位置"，不会出现莫名其妙的只读错误。
- 正面：愿意接受固定布局的用户可以获得接近"设备 appliance"的加固。
- 负面：默认模式爆炸半径较大——Helper 被攻破时可写整个文件系统；
  只能靠审计、RPC 白名单与最小能力集缓解。
- 负面：严格模式必须在安装时决定，事后切换需要迁移挂载点并重新生成 unit，
  文档必须写清这一点。

## Alternatives（替代方案）

1. **始终严格**：否决。会让"挂载到已有目录"这一常见需求直接失败，
   且失败信息离用户操作很远（表现为 mount 返回只读）。
2. **始终宽松、不提供严格模式**：否决。放弃了可加固路径，
   对把 NAS 当专用设备的用户不公平。
3. **把 Helper 放进容器**：否决。需要 privileged 容器才能 mount/format，
   与"核心服务不依赖容器运行时"冲突，隔离收益也很有限。
4. **完全丢弃所有 capabilities**：否决。`mount`、`mkfs`、`btrfs` 需要
   `CAP_SYS_ADMIN` 等能力，丢了就无法工作。
5. **用 `ReadWritePaths` 动态重载 unit**：否决。每次挂载新路径都重启 Helper，
   会打断正在执行的任务，且 unit 重载本身是特权操作。

## 参考

- `deploy/systemd/`（unit 与 socket 模板）
- `crates/ovonas-common/src/config.rs`（`StorageConfig.strict_pool_root`）


---

## 实施校正（2026-12-18）

后续 KVM 动态测试确认：任何会让 systemd 为 Helper 创建私有 mount namespace 的选项（`PrivateTmp=yes`、`PrivateMounts=yes`、`ProtectSystem=strict`、`ReadWritePaths=`）都会导致 Helper 执行的挂载只在私有命名空间可见，宿主机、Core、SMB/NFS 看不到存储池。因此当前实现为：

- Helper 使用 `PrivateTmp=no`、`ProtectSystem=no`、`ProtectKernelTunables=no`、`ProtectControlGroups=no`、`PrivateMounts=no`，保持与宿主机共享 mount namespace；其余 `NoNewPrivileges` / `SystemCallFilter=@system-service @mount` 等保留。
- `RestrictAddressFamilies` 包含 `AF_NETLINK`（`smbcontrol` 需要）。
- 严格模式不再用 systemd `ReadWritePaths`/`ProtectSystem=strict`，改由 Helper `policy::ensure_mount` 强制 `pool_root`。
