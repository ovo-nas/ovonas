# ADR-0020：文件共享协议（SMB / WebDAV / FTP）

- 状态（Status）：accepted
- 备注：2026-12-27 文件共享精简为 SMB / WebDAV / FTP 三协议开关，NFS 支持已移除（迁移 0015）。
- 日期（Date）：2026-12-12
- 相关：`ovonas.md` §6；ADR-0003、ADR-0019

## Context（背景）

共享协议的需求差异很大：SMB 必须由 Samba 提供；WebDAV/FTP 需要与 ovoNAS
用户体系集成，且不能绕过 Helper 的文件权限执行点。直接把三种协议都塞进
Helper 会扩大 root 攻击面；全部放 Core 又会让 Core 直接读用户数据。

## Decision（决策）

**SMB 由宿主机 Samba 提供；WebDAV/FTP 跑在 Core 进程内，文件 I/O 仍经 Helper。**

- 共享定义存 `shares` 表：`name/protocol/pool_id/path/read_only/guest_ok/
  enabled/allowed_users/allowed_groups`。
- SMB：
  - Core 把共享翻译成结构化 `SmbShareSpec`（绝对路径 + 允许的 uid/gid）；
  - Helper 生成 `/etc/samba/ovonas.d/ovonas-shares.conf`，校验路径/用户名，
    执行白名单命令 `smbcontrol smbd reload-config`；
  - 安装脚本只在主 `smb.conf` 不存在 include 时追加一次，并备份原文件；
  - Samba 密码仍由宿主机 `smbpasswd` 管理，ovoNAS v1 不代管。
- WebDAV：
  - Core 启动独立 axum/hyper 服务，监听 `[shares].webdav_bind`；
  - HTTP Basic Auth：ovoNAS 用户名 → 映射宿主机 Linux 账号 + Helper PAM 密码校验；
  - URL `/{share}/{path}`；用 `dav-server` 的 `DavFileSystem` 适配
    `FileAccess`（Helper RPC），删除进回收站。
- FTP：
  - Core 启动 `libunftp`，自定义 `Authenticator` + `StorageBackend`；
  - 虚拟根 `/` 列出可访问共享，`/{share}/...` 映射到共享；
  - 只读共享拒绝写命令；删除进回收站。
- 共享授权：`allowed_users` / `allowed_groups` 为空表示所有已映射用户；
  否则取并集。最终权限仍由 Helper 以目标 UID/GID 判定。

## Consequences（后果）

- 正面：SMB 复用成熟 Samba，不自己实现 SMB2；
- 正面：WebDAV/FTP 不直接碰 `/srv`，Core 被攻破也不能绕过 Helper 的
  `openat`/UID 权限检查（但仍可代表已映射用户请求，见已知债务）；
- 负面：WebDAV/FTP 的吞吐受 512 KiB RPC 分块限制；FTP RETR/STOR 在 v1
  用内存缓冲（上限 512 MiB），大文件需要后续流式化；
- 负面：Samba 用户密码未代管，管理员需要先 `smbpasswd -a`；
- 负面：WebDAV/FTP 的 LOCK/PROPPATCH/FTPS 未实现。

## Alternatives（替代方案）

1. **自己实现 SMB2 服务**：否决。SMB2 的认证、锁定、机会锁复杂度极高，
   且 Samba 已经是宿主机的标准组件。
2. **WebDAV/FTP 直接用 `LocalFs` 以 root 运行**：否决。会绕过 Helper 的
   UID/GID 与 `openat` 边界，等于新增第二个特权文件服务。
3. **给 Samba 配置 `force user`**：否决。会让所有 SMB 用户以同一 UID 访问，
   丢失多用户隔离。
4. **NFS 也放进本 ADR**：2026-12-15 已按同一模式补齐：共享协议增加 `nfs`，
   Helper 生成 `/etc/exports.d/ovonas.exports` 并执行 `exportfs -ra`；
   客户端列表按共享 `nfs_clients` 生成，权限仍由目标 UID/GID 判定。

## 参考

- `crates/ovonas-core/src/shares.rs`
- `crates/ovonas-core/src/smb.rs`
- `crates/ovonas-core/src/webdav.rs`
- `crates/ovonas-core/src/ftp.rs`
- `crates/ovonas-helper/src/smb.rs`
