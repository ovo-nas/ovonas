# ADR-0023：审计日志归档（SQLite → JSONL 文件）

- 状态（Status）：accepted
- 日期（Date）：2026-12-26
- 相关：`README.md` 审计与设置、ADR-0004、ADR-0015

## Context（背景）

设置页的“归档设置”最初只保存在浏览器 localStorage，收集的宿主机路径无法由浏览器执行，
也没有后端归档实现。审计数据由两部分组成：

1. SQLite `audit_events`：可查询、可清空、会随数据库增长；
2. `/var/log/ovonas/audit.log`：`root:nas 0620 + chattr +a` 的只追加留痕文件，Core 只写不可读。

## Decision（决策）

- 归档对象仅为 SQLite `audit_events`，不移动/截断追加式 JSONL 文件。
- 归档目录固定为 `<database.backup_dir>/audit/`（默认 `/var/lib/ovonas/backups/audit/`），
  文件权限 0600，文件名由服务端生成；不接受前端提交任意路径。
- 策略保存在 SQLite 单行表 `audit_archive_policy`（自动归档开关、按大小/按时间条件、保留份数）；
  归档历史保存在 `audit_archives`（文件名、时间范围、行数、字节数、SHA-256、触发方式）。
- 执行采用 Core 本地后台任务 `audit.archive`（target `audit/archive`），不增加 Helper RPC：
  1. 导出 `at <= cutoff` 的审计事件为 JSONL（逐行与原始事件 JSON 一致），文件 `sync_all` 并校验大小；
  2. 在事务中核对条数、删除已导出行、插入归档记录，写入 `audit.archive` 审计事件；
  3. 按保留份数清理已登记的旧归档文件。
- 修改策略与手动立即归档需要 Administrator + `audit.archive` 一次性票据（target `audit/archive`，
  plan 区分 `audit.archive.policy` 与 `audit.archive.run`）；自动归档由 Core 周期检查（每分钟）按策略入队，
  system actor 记录审计。
- 按大小触发时归档最旧约一半事件，保留足够余量；按时间触发时归档截止时间之前的全部事件。

## Consequences（后果）

- 正面：设置真正持久化并执行，归档文件落在 Core 沙箱可写目录内，不扩大特权面。
- 正面：持久化 JSONL 留痕文件不截断，保留防篡改语义。
- 负面：归档任务不做压缩/下载，不提供清理数据目录的界面；JSONL 追加日志滚动需要未来 Helper 支持。
- 负面：按大小阈值采用行字节数估算，非 SQLite 实际页大小，但按半量归档有充足余量。
