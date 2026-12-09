# ADR-0004：Task Manager 持久化状态机与重启恢复

- 状态（Status）：accepted
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §2.1、§21.1；ADR-0006、ADR-0007；`docs/架构骨架审查.md` §1.3

## Context（背景）

规格要求"浏览器关闭后任务继续、重新登录后能看到状态"，但任务只存在内存里时，
Core 重启（升级、崩溃、OOM）会让所有进行中的操作凭空消失：
用户看不到结果，Helper 侧可能已经把磁盘格式化了一半。

同时，pool 创建与磁盘清空若并发执行，会同时操作同一块设备，结果不可预测。

## Decision（决策）

任务状态**持久化到 SQLite**，字段至少包含：
`id / type / status / payload / progress / result / error / owner / audit_id / created_at / updated_at`。

状态机严格单向：

```text
queued ──► running ──► succeeded | failed | cancelled | interrupted
   └──────────────────► cancelled
```

- Core 启动时把残留的 `running` 一律标记为 `interrupted`，**不自动重试任何危险操作**；
  是否重试由用户显式发起，且视为一次新的高危操作（重新认证 + 新审计）。
- 同一目标设备（稳定标识）上的存储操作互斥排队；互斥键是设备而不是 pool 名。
- 排队中的任务可直接取消；运行中的任务只有 Helper 提供取消点时才真正取消，
  否则只记录"已请求取消"，避免把半完成状态伪装成 `cancelled`。
- 每个危险任务绑定一条 `audit_id`；任务结果**不替代**审计记录。
- 进度通过 SSE 推送，但 SSE 只是投影，任务表才是唯一事实来源。

## Consequences（后果）

- 正面：重启后用户能看到"发生了什么"，`interrupted` 明确表达"需要人工检查"，
  比自动重试安全得多（重试格式化可能作用在已变化的设备上）。
- 正面：设备级互斥把"pool create 与 wipe 并发"这类事故挡在调度层。
- 负面：状态迁移必须集中实现并拒绝非法迁移（含审计），否则会出现 `succeeded → running`。
- 负面：`interrupted` 是终态，恢复流程要靠用户新建任务，操作上多一步。
- 负面：payload 里可能含敏感参数，入库前需脱敏（密码永不入 payload）。

## Alternatives（替代方案）

1. **纯内存任务表**：否决。直接违反"浏览器关闭后仍可查看"；重启即丢失全部证据。
2. **用 systemd transient unit 承载任务**：否决。能活过 Core 重启，但结构化错误、
   进度、取消语义都要另造一层，且审计与任务关联会更散。
3. **引入通用作业队列（如 apalis/sidekiq 风格）**：否决。多一个依赖与一套语义，
   而本项目只需要单机、单写者、少量长任务。
4. **失败后自动重试**：否决。危险操作不是幂等的；磁盘状态在重启后可能已改变，
   自动重试等于绕过用户授权。

## 参考

- `crates/ovonas-common/src/task.rs`（状态机与迁移校验）
- `crates/ovonas-common/src/audit.rs`（`AuditId` 关联）
