# ADR-0002：高危操作二次认证

- 状态（Status）：accepted
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §3.1、§21.1；ADR-0009；`docs/架构骨架审查.md` §1.1

## Context（背景）

授权链原本是断的：Helper 只认 `SO_PEERCRED` 里的 `nas` uid，
规格又明确"Core 传来的管理员身份不能当作独立认证凭据"。
这意味着 pool 创建、磁盘清空、格式化这类操作，在 Helper 侧没有任何"人授权过"的证据；
Core 一旦被攻破，攻击者就能以 `nas` 身份驱动 root Helper。

管理员身份绑定的是宿主机 sudo 用户，而 Core 不允许保存 root/sudo 密码。
另外，若用户配置了 `NOPASSWD: ALL`，任何"检查 sudo 是否需要密码"的方案都会直接放行。

## Decision（决策）

高危操作采用**密码直接校验 + Helper 自签一次性授权**：

1. Web/CLI 弹出重新认证，用户在 TLS 连接上输入 sudo 密码；
2. Core 只把密码放入**一次** RPC 请求转发，不落盘、不写日志，用完 `zeroize`；
3. Helper 用 PAM service **`ovonas`** 校验（不复用 `/etc/pam.d/sudo`，避免改动宿主机 sudo 策略）；
4. 校验通过后，Helper **在自己进程内**签发一次性授权：
   `op_type / target_stable_id / operation_digest / expires_at(≈120s) / nonce`，
   用 HMAC-SHA256 签名，密钥文件仅 root 可读（`0600`）；
5. 高危 RPC 必须携带该授权；Helper 校验操作类型、目标稳定标识与摘要后**立即作废**；
6. `SO_PEERCRED` 的 uid == `nas` 仍是第一道检查；
7. **NOPASSWD 用户同样必须输入密码**，不做任何豁免。

PAM service 文件由安装脚本按发行版生成。实现位于独立仓库 `ovonas-pam`
（`crates/ovonas-pam`）：用 `pam` crate 的安全封装，不手写 FFI，也不放开 workspace 的
`forbid(unsafe_code)`。Helper 默认启用 `pam` feature；未启用或 PAM 初始化失败时仍然
**fail-closed**（`RejectingVerifier` / `VerifyError::Unavailable`），`dev-auth` feature 的
静态校验器只用于本地开发与测试。PAM 校验在 `spawn_blocking` 中执行，避免阻塞 RPC acceptor。

## Consequences（后果）

- 正面：授权由"知道该 sudo 用户密码的人"给出，Helper 不信任 Core 声称的身份；
  Core 被攻破也无法凭空造出授权，最多只能暴力尝试密码（且受 PAM 锁定策略约束）。
- 正面：票据绑定操作摘要与目标，重放、换目标、超期都会被 `rpc.ticket_*` 稳定码拒绝。
- 负面：CLI 无法用于 cron/自动化；每次调用都要交互输入密码（见 ADR-0017）。
- 负面：PAM 是 C 库，需要系统 `libpam` 开发文件与专用 service 配置；构建与部署多一个
  原生依赖。实现被隔离在 `ovonas-pam` 仓库，第三方绑定库的 `unsafe` 不进入 Core / Helper
  的代码面。
- 负面：密码在 Core 与 Helper 内存中各存在极短时间，必须靠 `SecretString` 与审计脱敏兜底。

## Alternatives（替代方案）

1. **`sudo -S` 子进程校验**：否决。等于给 Helper 开一个 shell 面；`NOPASSWD` 会直接绕过；
   无法把"这次授权"绑定到具体操作与目标；输出解析脆弱。
2. **Core 持有管理员令牌、Helper 信任 Core**：否决。这正是审查指出的断链；
   一次 Core 沦陷即等价于 root。
3. **要求 root 密码**：否决。多数发行版默认禁用 root 登录，且扩大了凭据面。
4. **仅校验 sudo 组成员资格**：否决。没有"人此刻在场"的证据，效果等同 NOPASSWD。
5. **TOTP / WebAuthn 二次因子**：暂缓。可作为将来的附加因子，但它证明不了
   "该账号具备 sudo 权限"，仍需要 PAM 这一层。

## 参考

- `crates/ovonas-rpc/src/pam.rs`、`crates/ovonas-rpc/src/ticket.rs`
- `deploy/pam.d/ovonas`（安装脚本生成）


---

## 2026-12-19 补充：统一使用映射的 Linux 账号密码

为满足“用户所见即所得”并消除额外凭据表，Demo 将认证统一到映射的宿主机 Linux 账号：每个 ovoNAS 用户解析到宿主机 UID 对应的 Linux 用户名；Web/API 登录（`user_authenticate`）、WebDAV/FTP 与高危操作二次认证（`verify_password`）全部由 Helper 走 PAM `ovonas` 校验同一个 Linux 密码。Core 用户表不再保存密码哈希（迁移 0009 删除 `password_hash`）；创建用户或修改密码时 Helper 通过 `user_set_password` 执行无参数 `chpasswd` 更新对应 Linux 账号密码（stdin 传入并零化，拒绝换行/NUL），Samba 密码继续同步。Core 不再保留 `credentials.map` 或独立 Argon2 校验路径。
