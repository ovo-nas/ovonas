# 贡献指南

感谢参与 ovoNAS。本项目是**系统管理软件**：一个错误的挂载或格式化会毁掉用户数据，
因此对依赖方向、检查项与危险操作流程的要求比普通应用更严格。

先读：

- [`ovonas.md`](ovonas.md) —— 产品边界与已定契约（尤其 §16、§17、§21）。
- [`docs/adr/`](docs/adr/README.md) —— 为什么这样分层、为什么这样授权。
- [`SECURITY.md`](SECURITY.md) —— 安全问题不要开公开 issue。

## 开发环境

- Linux + Rust stable（`rust-toolchain.toml` 已固定工具链与组件）。
- Node.js 22（仅前端）。
- 前端与 Core 的联调方式见 `README.md` 与 `web/README.md`。

## 仓库结构

ovoNAS 采用多仓库布局（ADR-0018）：

- 超项目 `ovo-nas/ovonas`：`docs/`、`deploy/`、`ovonas.md` 与本地 workspace 清单；
- 部件仓库 `ovo-nas/ovonas-{common,rpc,pam,storage,helper,core,cli}` 与 `ovo-nas/ovonas-web`，
  以 Git submodule 挂在超项目下；
- 每个部件自包含，内部依赖写成 `path = "../ovonas-common"`，因此本地必须并列检出；
- 跨仓库改动遵循「被依赖仓库先合并并打 tag → 依赖方更新 → 超项目更新子模块指针」。

只改一个部件时，在该子仓库内执行下面的检查即可；CI 会自动并列检出依赖仓库。

## 依赖规则（不可协商）

| 规则 | 原因 |
|---|---|
| `common` 不依赖任何业务 crate | 它是 Core / Helper / CLI 唯一的契约来源 |
| `helper` 不依赖 `core` | 特权侧必须独立判断，不能复用 Core 的身份结论 |
| `pam` 只依赖 `rpc` 的契约与 `common` 的类型 | PAM 是系统库封装，不能把业务或特权逻辑带进去 |
| `core` 不直接执行特权命令 | 所有特权操作只经 `rpc` → `helper` |
| `cli` 只依赖 `common` + HTTP 客户端 | CLI 不得绕过 Core / Helper 的安全规则 |
| 业务模块不反向依赖 `core` | 用 trait 注入能力，避免循环依赖 |
| `storage` 只做纯逻辑 | 它同时被 Core 与 Helper 使用，不能有副作用 |

新增跨进程数据结构时，**先**放进 `ovonas-common`（`crates/ovonas-common`），再在两侧使用。
需要新的 crate 时，先写 ADR 说明边界，并新建独立仓库，不要塞进已有部件。

## 当前 Demo 范围（2026-12-20）

代码已覆盖认证引导、RBAC、存储池全生命周期（含 Btrfs 在线扩容与自动挂载）、文件管理与回收站、后台任务、SMB/NFS/WebDAV/FTP(S)、审计日志、设置子页、依赖探测、用户态 Podman 运行时探测及当前用户的容器/镜像管理（启停重启删除/日志/镜像删除，变更票据化）、审计 JSONL 只追加、Core 内置 HTTPS。尚未开放的能力（应用商店 Compose 自动部署/更新/卸载、Podman 自动安装、后台自动归档、本地 CA/证书轮换、Btrfs 设备移除/替换等）在 README「已知边界」列出；提交相关功能时不要通过伪造结果绕过未实现接口。

## 提交规范

提交信息使用 Conventional Commits 前缀：

```text
feat(core): 增加 /api/v1/system/info
fix(rpc): 拒绝超长帧而不是截断
docs(adr): 补充 0013 的容量展示取舍
refactor(helper): 抽出设备复检逻辑
test(rpc): 覆盖过期票据
chore(ci): 缓存 cargo registry
```

- 一个提交只做一件事；格式化改动单独提交，便于 review。
- 描述写"为什么"，代码本身说明"怎么做"。
- 涉及用户可见行为变化时，同步更新对应 README / `docs/architecture.md` / `ovonas.md` 或 ADR。

## 必须通过的检查

合并前，本地与 CI 都必须通过：

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace --all-targets
```

- 不允许 `#[allow(...)]` 压制 clippy 警告来"过关"；确有必要的，需在 PR 中说明原因。
- 新增逻辑必须有测试；涉及路径、设备标识、票据的，必须有**拒绝路径**的测试
  （越界、符号链接、过期、目标不符），只测成功路径不算完成。
- 前端改动需在 `web/` 下通过 `npm run typecheck`、`npm run build`；新增交互需检查键盘可达性、空态与移动端布局。

## 代码约束

- **禁止 `unsafe`**：各仓库的 lint 已设 `unsafe_code = "forbid"`（子仓库同样继承这条规则）。
  确需 FFI（例如 PAM 绑定）时，单独建 crate、单独评审、单独 ADR，不得就地放开。
- **禁止 panic 处理用户输入**：解析、路径、RPC 帧一律返回结构化错误；
  Helper 侧任何 panic 都等于拒绝服务。
- **禁止把密码写入日志、错误、任务 payload 或审计**；密码容器用 `SecretString`，
  用完零化。
- 时间、路径、设备标识使用强类型（`common` 中的 ID 类型），不要传裸 `String`。
- 不引入新的重量级依赖而不说明理由；`Cargo.lock` 的变更要能解释。

## 危险操作相关代码

凡是能删除数据、改变挂载、格式化设备、修改系统配置的代码，必须同时具备：

1. **授权**：走 ADR-0002 的一次性票据，校验操作类型、目标稳定标识与操作摘要；
2. **审计**：成功与拒绝都写审计，携带 `AuditId`，不得只记成功；
3. **目标复检**：Helper 在执行前重新扫描设备/路径，不能沿用 Core 传来的结论；
4. **明确目标**：RPC 与 UI 都展示设备型号/序列号/容量或完整路径，禁止模糊的"确认"；
5. **可中断**：长操作走 Task Manager，支持进度与结构化错误，不在 HTTP 请求里同步阻塞。

新增高危操作时，先更新 `ovonas.md` §21.1 的操作清单与 ADR-0002 的适用范围。

## 多仓库提交与推送顺序

根仓库的 submodule 指针必须指向已推送的子仓库 commit，否则 GitHub 递归检出会失败。
跨仓库契约变更按以下顺序推送：`ovonas-common` → `ovonas-rpc`/`ovonas-storage` → `ovonas-helper`/`ovonas-core`/`ovonas-cli` → `ovonas-web` → 根仓库 `ovonas`。
子仓库的独立 CI 会从默认分支检出依赖仓库，因此更不要先推送引用新契约的仓库再推依赖仓库。

## 文档

- 当前实现口径以根 `README.md` 与 `docs/architecture.md` 为准。
- 架构级决策写 ADR（模板见 `docs/adr/README.md`），不要只写在 PR 描述里。
- 中文为主；文件名、代码、命令、错误码保持原文。
- 品牌写作 `ovoNAS`，技术标识一律小写 `ovonas`（见 ADR-0017）。

## 许可证

贡献即表示同意以 [AGPL-3.0-or-later](LICENSE) 授权。
不要引入与 AGPL 不兼容的代码或依赖。
