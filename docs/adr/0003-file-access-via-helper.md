# ADR-0003：所有用户文件访问经 Helper

- 状态（Status）：accepted
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §5、§6.3、§21.2；ADR-0001、ADR-0011；`docs/架构骨架审查.md` §1.2

## Context（背景）

Core 以非特权用户 `nas` 运行，却要提供文件浏览器、WebDAV、上传下载，并执行
"UID/GID 权限检查"和"修改文件权限"。这两件事在 `nas` 身份下无法兑现：
`nas` 只能看到 `other` 位，无法代表任何目标用户。

若让 Core `seteuid` 到目标用户，它就需要 `CAP_SETUID`，等于放弃"非特权"这一前提。
WebDAV 若在 Core 内自行实现，也会复制出第二套权限判断，最终与文件浏览器不一致。

## Decision（决策）

**Helper 是唯一的文件权限执行点，Core 永远不以目标用户身份访问用户数据。**

- Core 只传 `user_id + 逻辑路径 + 操作`（另加 etag、覆盖策略等参数）；
- Helper 校验 `user_id` 与宿主机 UID/GID 的映射以及该用户对目标池的权限；
- Helper 以已注册存储池的挂载点为根，先 `open` 根目录 fd，再用 `openat`/`unlinkat`/
  `renameat2`/`fstatat` 等 `*at` 系列逐级操作，**每一级都做符号链接检查**，
  越界（含 `..`、绝对路径注入、挂载点逃逸）一律拒绝；
- 实际操作以目标 UID/GID 执行；Core 只持有元数据与操作结果；
- 文件浏览器、上传下载、WebDAV、CLI 的文件操作**共用**这一个抽象，不允许各写一套；
- 大文件不走 1 MiB 的 RPC 帧，改走独立流通道（见 ADR-0009）。

## Consequences（后果）

- 正面：权限语义只有一份实现，审计点也只有一处；Core 沦陷不等于可读全盘。
- 正面：`openat` + 目录 fd 消除 TOCTOU，逐级 `O_NOFOLLOW` 能挡住符号链接逃逸。
- 负面：Helper 成为 I/O 热路径，其健壮性与性能直接决定文件功能体验。
- 负面：Helper 需要 `CAP_SETUID`/`CAP_SETGID`/`CAP_DAC_*` 等能力，
  沙箱配置因此不能过于严格（见 ADR-0010），爆炸半径比纯只读 Helper 更大。
- 负面：新增一个 RPC 往返，目录列表与批量操作要批量化，否则延迟明显。

## Alternatives（替代方案）

1. **Core 持有 `CAP_DAC_READ_SEARCH`/`CAP_SETUID`**：否决。一次路径校验漏洞即是全盘读写，
   违背"Core 不持有特权"的核心前提。
2. **给 `nas` 加 POSIX ACL**：否决。ACL 只能授"更宽"的权限，无法表达"以 uid 1001 身份写"，
   还会永久污染用户数据的权限位。
3. **每用户一个守护进程**：否决。进程数量、生命周期与升级复杂度都不可接受。
4. **Core 内 FUSE 挂载**：否决。需要 `/dev/fuse` 与额外内核交互，故障面更大，
   且无法解决"以谁的身份落盘"。
5. **文件操作直连 SMB/NFS 客户端**：否决。绕过 Core 的授权与审计，且 WebDAV 仍需自己实现。

## 参考

- `ovonas.md` §21.2
- 相关实现：`crates/ovonas-helper`（文件能力）、`crates/ovonas-common/src/rpc.rs`（请求类型）
