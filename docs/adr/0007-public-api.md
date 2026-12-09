# ADR-0007：对外 API 契约

- 状态（Status）：accepted
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §16、§19-2、§21.1；ADR-0002、ADR-0008

## Context（背景）

Web UI、`ovocli` 与将来的第三方客户端必须共用同一套业务 API（原则 8）。
需要同时解决：版本演进、错误可编程处理、会话载体、长任务进度、文件下载。

如果错误只有人类可读的 message，CLI 与前端就只能匹配字符串；
如果会话放在 `localStorage`，XSS 即可窃取；如果任务进度用轮询，连接数与延迟都难看。

## Decision（决策）

- **REST/JSON**，OpenAPI 由 `utoipa` 从代码注解生成，避免文档与实现漂移；
- 路径版本：`/api/v1/...`，**只有破坏性变更才升主版本**，旧版本保留一个发布周期；
- 错误统一 `application/problem+json`（RFC 9457），`code` 为稳定机器码，
  如 `storage.device_busy`、`auth.reauth_required`、`rpc.ticket_expired`；
  人类可读文案可翻译，客户端只依赖 `code` 与 HTTP 状态；
- Web 会话：`HttpOnly + Secure + SameSite=Lax` Cookie + 服务端会话表 + CSRF token
  （双提交或同步令牌），状态变更请求必须校验；
- 任务进度用 **SSE**（`text/event-stream`），支持 `Last-Event-ID` 重连；
- 文件下载用分块响应（`Content-Length` + `Range`），上传走流式 body，不整块进内存；
- 反向代理只信任显式配置的代理，不无条件采信 `X-Forwarded-*`。

## Consequences（后果）

- 正面：CLI 与前端共用一套语义；稳定错误码让客户端能分支处理（例如遇到
  `auth.reauth_required` 就弹重新认证）。
- 正面：Cookie 不暴露给 JS，配合 CSRF 可抵御常见的 XSS 窃取与跨站提交。
- 负面：Cookie 方案要求 HTTPS 与正确的 SameSite/域名配置，本地开发需额外放宽。
- 负面：SSE 是单向的，上传进度等场景仍需轮询或独立通道；部分代理会缓冲 SSE，需要文档提示。
- 负面：一个发布周期的版本重叠意味着旧 handler 要保留，测试矩阵变大。

## Alternatives（替代方案）

1. **GraphQL**：否决。鉴权、缓存、限流都要重新设计；本项目资源模型简单，收益不足。
2. **gRPC / gRPC-web**：否决。浏览器侧需要代理，调试与 curl 验证困难；
   RPC 已经用于 Core↔Helper（ADR-0009），对外不必重复。
3. **Bearer token 放 localStorage**：否决。XSS 直接拿到长期凭据，且无法便捷吊销；
   Cookie + 服务端会话表可即时失效。
4. **WebSocket 推送进度**：否决。只需要服务端→客户端单向流，SSE 更简单且天然走 HTTP。
5. **在响应体里用 `{ok, data, error}` 包装**：否决。无法利用 HTTP 语义，
   代理/监控看不到错误率；problem+json 是标准做法。

## 参考

- `crates/ovonas-common/src/error.rs`（`codes`）
- `crates/ovonas-common/src/lib.rs`（`API_PREFIX`）
