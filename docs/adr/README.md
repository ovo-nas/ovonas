# 架构决策记录（ADR）

> 当前实现状态：Demo 基线 `0.1.0`（2026-12-18）。ADR 记录的是决策约束；当前功能完成度、已知边界与最新交互请以根 [`README.md`](../../README.md)、[`docs/architecture.md`](../architecture.md) 与各子仓库 README 为准。

本目录记录 ovoNAS 的**不可逆或高成本**架构决策。代码、提交信息、评审意见都会过时，
ADR 是"为什么当时这么定"的唯一权威来源。

- 规格正文：`ovonas.md`（做什么）。
- 审查与论证过程：`docs/架构骨架审查.md`（为什么是这些契约）。
- 本目录：把已定契约固化成**可引用的编号决策**，供实现与后续变更对照。

## 状态说明

| 状态 | 含义 |
|---|---|
| `proposed` | 提案，尚未生效；实现不得依赖。 |
| `accepted` | 已接受并生效；实现必须遵守。当前全部 ADR 均为该状态。 |
| `superseded` | 已被新 ADR 取代；保留原文，头部注明取代者。 |
| `deprecated` | 不再推荐，但尚未找到替代方案。 |

状态变更**不删除历史**：修改决策应当新写一条 ADR，并在新旧两条的头部互相链接。

## 编号规则

- 文件名 `NNNN-kebab-case-title.md`，四位数字、从 `0001` 递增，**永不复用**。
- 编号只表示记录顺序，不表示优先级或依赖顺序。
- 被取代的 ADR 保留原编号与文件，状态改为 `superseded`。
- 代码注释用 `ADR-0007` 形式引用；正文里的相对链接指向具体文件。

## 列表

| 编号 | 标题 | 状态 | 日期 |
|---|---|---|---|
| [0001](0001-workspace-layout.md) | Workspace 与 6 crate 布局、依赖规则 | accepted | 2026-12-09 |
| [0002](0002-reauth-via-sudo-password.md) | 高危操作二次认证：sudo 密码 + Helper 一次性授权 | accepted | 2026-12-09 |
| [0003](0003-file-access-via-helper.md) | 所有用户文件访问经 Helper | accepted | 2026-12-09 |
| [0004](0004-task-manager-state-machine.md) | Task Manager 持久化状态机与重启恢复 | accepted | 2026-12-09 |
| [0005](0005-rbac-matrix.md) | RBAC v1 权限矩阵 | accepted | 2026-12-09 |
| [0006](0006-sqlite-sqlx.md) | SQLite + sqlx、迁移与升级前备份 | accepted | 2026-12-09 |
| [0007](0007-public-api.md) | 对外 API：REST/JSON、版本、错误码、会话、SSE | accepted | 2026-12-09 |
| [0008](0008-frontend-stack.md) | 前端 React + TypeScript + Vite + TanStack Query | accepted | 2026-12-09 |
| [0009](0009-rpc-protocol.md) | Core ↔ Helper RPC 协议 | accepted | 2026-12-09 |
| [0010](0010-helper-sandbox.md) | Helper 沙箱：默认宽松 + 可选严格模式 | accepted | 2026-12-09 |
| [0011](0011-file-concurrency-trash.md) | 文件并发控制与回收站 | accepted | 2026-12-09 |
| [0012](0012-network-readonly.md) | 网络管理：第一阶段只读、将来 commit-confirm | superseded | 2026-12-09 |
| [0013](0013-storage-semantics.md) | 存储语义：Pool、稳定标识、系统盘保护、容量展示 | accepted | 2026-12-09 |
| [0014](0014-catalog-trust.md) | Catalog 信任模型：GPG 验签、固定 commit、风险预检 | accepted | 2026-12-09 |
| [0015](0015-backup-and-distribution.md) | 备份恢复、多发行版与双架构发布 | accepted | 2026-12-09 |
| [0016](0016-raw-config-editing.md) | 原始配置编辑边界 | accepted | 2026-12-09 |
| [0017](0017-naming-and-cli-identity.md) | 命名与 CLI 身份 | accepted | 2026-12-09 |
| [0018](0018-multi-repo-topology.md) | 多仓库布局（超项目 + 子仓库） | accepted | 2026-12-09 |
| [0019](0019-file-api.md) | 文件 API 的分块传输与会话 | accepted | 2026-12-11 |
| [0020](0020-share-protocols.md) | 文件共享协议（SMB/WebDAV/FTP） | accepted | 2026-12-12 |
| [0021](0021-app-catalog.md) | 应用运行时与本地 Compose Catalog（v1） | superseded（运行时部分由 0022 取代） | 2026-12-15 |
| [0022](0022-podman-rootless-runtime.md) | 用户态（rootless）Podman 作为唯一内置容器运行时 | accepted | 2026-12-20 |

## 新写一条 ADR

1. 复制下面的骨架，取下一个未使用的编号。
2. 至少回答：问题是什么、选了什么、**为什么**、代价是什么、否掉了哪些方案以及为什么。
3. 只写决策与权衡，不复述规格条目；规格变更时先改 `ovonas.md`，再补/改 ADR。
4. 在本文列表里加一行，并在相关 ADR 与代码注释中加上引用。

```markdown
# ADR-NNNN：标题

- 状态（Status）：proposed
- 日期（Date）：YYYY-MM-DD
- 相关：ADR-XXXX、`ovonas.md` §N

## Context（背景）
## Decision（决策）
## Consequences（后果）
## Alternatives（替代方案）
```
