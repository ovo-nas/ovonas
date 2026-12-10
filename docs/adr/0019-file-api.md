# ADR-0019：文件 API 的分块传输与会话

- 状态（Status）：accepted
- 日期（Date）：2026-12-11
- 相关：`ovonas.md` §5、§21.2；ADR-0003、ADR-0009、ADR-0011

## Context（背景）

文件浏览器、上传下载与 CLI 都需要读写用户数据，但 RPC 帧上限是 1 MiB，
不能把整个文件塞进一个 JSON 帧；同时 Core 不能落盘，也不能把文件缓存到
`/var/lib/ovonas`（那会变成第二份用户数据，且跨文件系统）。

## Decision（决策）

**分块 + 会话，不新增第二条 socket。**

- Core 通过现有的 Helper RPC 通道传输文件内容，每块 `FILE_CHUNK_MAX = 512 KiB`，
  base64 后约 683 KiB，仍在 1 MiB 帧内；
- Helper 在内存里维护文件会话（最多 64 个，空闲 10 分钟过期）：
  - 写会话：在目标父目录创建 `.ovonas-upload-<uuid>` 临时文件，按 `offset`
    顺序写入；`close` 时 `fsync` + `chmod` + `renameat2` 原子落位；
    `abort` 或会话过期删除临时文件；
  - 读会话：打开文件后按 `offset/len` 返回 base64 分块，`eof` 标记结束；
- HTTP 层：
  - `PUT /api/v1/storage/pools/{id}/files?path=…` 流式读取请求体，边读边转发，
    Core 不缓存整个文件；
  - `GET /api/v1/storage/pools/{id}/files/content?path=…` 用 `Body::from_stream`
    边读边返回，带 `Content-Length` 与 `Content-Disposition`；
- 删除仍然走一次性票据（`file.delete`），上传/新建只做 RBAC 与 Helper 的
  UID/GID 权限检查；
- 所有路径都是相对存储池挂载点的逻辑路径，Helper 逐级 `openat(O_NOFOLLOW)`。

## Consequences（后果）

- 正面：不需要新增特权端口/协议，审计与授权仍只有一套；
- 正面：Core 内存占用与文件大小无关，只与并发块数有关；
- 负面：大文件会产生较多 RPC 往返（每 512 KiB 一次），局域网可用，
  广域/高延迟场景需要后续的独立流通道（ADR-0009 已预留）；
- 负面：Helper 需要持有打开的文件描述符，必须限制会话数量与空闲时间，
  防止 Core 异常退出后临时文件长期残留。

## Alternatives（替代方案）

1. **把帧上限提高到 64 MiB**：否决。一个坏帧就能让 Helper 分配大块内存，
   破坏现有的帧上限防护。
2. **Core 先写临时文件再让 Helper 移动**：否决。临时文件所在的文件系统
   未必与目标池同盘，跨盘移动退化为复制，且 Core 接触了用户数据。
3. **新增专用文件 socket / HTTP 端口**：暂缓。需要第二套认证与审计，
   收益只有吞吐；等分块 RPC 成为瓶颈再按 ADR-0009 扩展。

## 参考

- `crates/ovonas-common/src/rpc.rs`（`File*Params`、`FILE_CHUNK_MAX`）
- `crates/ovonas-helper/src/files.rs`
- `crates/ovonas-core/src/api/files.rs`
