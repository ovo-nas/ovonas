# ADR-0017：命名与 CLI 身份

- 状态（Status）：accepted
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §9、§21.1；ADR-0002；`docs/架构骨架审查.md` §1.5、§2.7

## Context（背景）

文档里曾同时出现 `ovoNAS`、`OvoNAS`、`OwoNAS` 三种写法；目录与 crate 名大小写混用。
这不只是美观问题：Linux 路径、DNS 主机名、systemd unit 名、crate 名都对大小写敏感，
大小写不敏感的文件系统（macOS、部分 SMB 挂载）会让"看起来一样"的两个路径变成同一个。

CLI 的身份同样未定：它与 Web 共用后端，但若使用长期 token，就需要在磁盘上存凭据，
扩大了泄露面；若复用 Web 会话 Cookie，又引入 CSRF 与过期语义。

## Decision（决策）

**命名**

- 品牌与面向用户的文案：**`ovoNAS`**（固定大小写）。
- 技术标识一律小写：路径（`/etc/ovonas`、`/var/lib/ovonas`）、crate（`ovonas-common`）、
  配置项、systemd unit（`ovonas-core.service`）、主机名（`ovonas.local`）。
- 二进制：`ovonas-core`、`ovonas-helper`、`ovocli`。
- CLI 子命令风格：`ovocli install/update/remove/list/logs`；
  `ovosearch`、`ovoinstall` 等只作为可选的软链接别名，不单独实现逻辑。

**CLI 身份**

- `ovocli` **每次调用都提示输入 sudo 密码**，通过 HTTPS 提交给 Core，
  由 Core 转发给 Helper 走 PAM 校验（同 ADR-0002）。
- **不在磁盘落地任何长期凭据**：不写 token 文件、不读 `$OVONAS_TOKEN`、
  不使用 keyring；密码只存在于进程内存，用完零化。
- 非交互环境（无 TTY）直接报错并说明原因，不静默失败。
- 与 Web 完全同权：同一套 `/api/v1`、同一套 RBAC、同一套审计。

## Consequences（后果）

- 正面：文档、路径、命令一致，搜索与排障不再需要猜大小写。
- 正面：CLI 泄露后不会留下可复用的凭据；没有"长期 token 忘了吊销"的问题。
- 负面：**cron/自动化不可用**（v1 明确不支持），需要自动化的用户只能等将来的
  受控凭据机制（必须单独 ADR）。
- 负面：每次输入密码对高频使用不友好；但换来的是凭据面最小。
- 负面：`ovocli` 需要在无 TTY 时正确检测并给出可操作提示。

## Alternatives（替代方案）

1. **OAuth device flow / 长期 API token 存 `~/.config/ovonas/`**：否决。
   磁盘上的长期凭据可被任意同用户进程读取，且需要吊销与轮换机制。
2. **复用 Web 会话 Cookie**：否决。CLI 需要处理 CSRF、Cookie 过期与 TLS 信任，
   体验差且容易把会话文件落盘。
3. **`ovocli` 设 setuid**：否决。setuid 二进制是最经典的提权面，
   且它本来就不需要特权（特权在 Helper）。
4. **保留混合命名**：否决。已导致文档错误与路径混淆，修复成本随代码增长。
5. **让 CLI 直连 Helper socket**：否决。会绕过 Core 的会话、RBAC 与审计，
   与"CLI 不得绕过安全规则"直接冲突。

## 参考

- `crates/ovonas-cli`（`ovocli` 入口）
- `deploy/systemd/`（unit 命名）
