# ADR-0009：Core ↔ Helper RPC 协议

- 状态（Status）：accepted
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §16、§19-4；ADR-0001、ADR-0002、ADR-0003

## Context（背景）

Core 与 Helper 是两个独立进程、两个信任域，通过 `/run/ovonas/helper.sock` 通信。
协议要同时满足：

- 两侧用同一份 Rust 类型，不能各写一份结构体；
- 升级时 Core 与 Helper 可能短暂版本不一致（先后重启）；
- 协议错误不能把 Helper 拖进 panic，也不能让它执行"半个请求"；
- 需要人可读、可抓包排查，且不能给 Helper 开任意命令执行面。

## Decision（决策）

- 传输：Unix domain socket；连接建立后**先** `SO_PEERCRED` 校验 uid（必须是 `nas`），
  再解析任何字节；
- 分帧：4 字节大端长度前缀 + JSON 负载，**单帧上限 1 MiB**；超限直接断开；
- 消息：`serde` 的 **tagged enum**，固定白名单方法，不做动态派发；
- 信封带 `protocol_version`，不兼容时回 `rpc.protocol_mismatch` 并记审计；
- 收到**未知变体**：忽略该消息并写审计（不 panic、不断连），保证滚动升级可用；
- 二次认证的票据（见 ADR-0002）随高危请求携带，Helper 校验后立即作废；
- 大文件/大目录结果**不走 RPC 帧**，改走独立流通道，避免把 1 MiB 限制变成业务限制。

## Consequences（后果）

- 正面：JSON 可读，抓包与日志能直接看到方法与参数（密码字段在序列化前即被排除/脱敏）。
- 正面：未知变体忽略 + 版本字段，让"先升级 Helper 再升级 Core"不会互相打挂。
- 负面：JSON 有编码开销，二进制数据需 base64；吞吐不如 bincode/protobuf。
- 负面：忽略未知消息可能掩盖 bug，必须配审计与指标（计数），定期检查。
- 负面：1 MiB 上限要求所有 list 类接口分页，不能"一次返回全部"。

## Alternatives（替代方案）

1. **bincode / postcard**：否决。无自描述、字段增删即破坏兼容，
   跨版本升级需要自己维护 schema 演化，调试也不可读。
2. **protobuf / gRPC over UDS**：否决。需要代码生成与工具链，
   两个进程、十几个方法的规模不值得；gRPC 的流语义也会和现有帧层重复。
3. **换行分隔 JSON（NDJSON）**：否决。JSON 字符串里的换行需要转义，容易实现错；
   长度前缀对二进制更稳。
4. **Helper 暴露 CLI 子命令、Core 调用 `exec`**：否决。等于开 shell 面，
   参数注入与权限校验都无法集中，违背"只接受结构化 RPC"。
5. **共享内存 / D-Bus**：否决。D-Bus 引入策略配置与依赖；共享内存的同步与生命周期更复杂。

## 参考

- `crates/ovonas-common/src/rpc.rs`（消息定义与 envelope）
- `crates/ovonas-rpc/src/frame.rs`（`MAX_FRAME_BYTES`、读写帧）
- `crates/ovonas-rpc/src/peer.rs`（`SO_PEERCRED`）
