# ADR-0024：应用商店安全部署子集

- 状态（Status）：accepted
- 日期（Date）：2026-12-26
- 相关：ADR-0014、ADR-0021、ADR-0022、`crates/ovonas-common/src/app.rs`

## Context（背景）

本地 Catalog 已能浏览、展示风险和 Compose，但安装原本返回 `app.install_unsupported`。
Catalog 是不可信内容：任意 Compose YAML 的 `privileged`、host 网络、bind mount、
`cap_add`、`devices`、build/env_file 或变量占位都可能把应用变成宿主机后门；同时需要
防止“预览 A、部署 B”的内容替换与用户自建 Compose 项目命名冲突。

## Decision（决策）

- 仅部署管理员预置本地 Catalog 中的应用；不执行仓库脚本、不引入 Git 拉取/GPG 验签。
- 共享模块 `ovonas-common::app` 提供阻断式 `validate_compose_subset`：
  - 顶层只允许 `services` / `volumes` / `version`；
  - 服务只允许白名单字段：`image`、`container_name`、`restart`、`command`、
    `entrypoint`、`environment`（字面量，禁止 null 透传）、`ports`（短语法，宿主端口 ≥1024）、
    `volumes`（只允许顶层声明的命名卷）、`labels`（禁止 `ovonas.*`）、`depends_on`；
  - 拒绝 `privileged`、host 网络/PID/IPC、`cap_add`、`devices`、`security_opt`、
    bind mount、`build`、`env_file`、`extends`、`include` 与 `$VAR`/`${VAR}` 占位。
- 固定 Compose 项目名 `ovonas-app-<sha256(app_id) 前 12 位>`，不超过 32 字符，与用户自建项目隔离。
- 票据摘要绑定 `action + app_id + version + repository + commit + compose_sha256`；
  Core 在 API 校验后入队任务，Helper 独立重算实现同一校验、重算 Compose SHA-256 与票据摘要，
  再复用固定 `podman-compose -p <project> -f compose.yaml up -d / down` 模板。
- 安装/更新/卸载都在后台任务执行（900 秒 Helper 超时），票据仅存 TaskManager 内存、不落库；
  成功后 Core 写入/删除 `installed_apps`（按用户隔离）；卸载调用 Compose Remove 只删项目目录与记录，命名卷保留。
- 更新先按旧 Compose `down` 再写入新 Compose `up -d`，避免 podman-compose 1.0.x 对同名容器直接 up 失败；
  安装失败重试仅允许覆盖内容完全相同的残留 compose。

## Consequences（后果）

- 正面：在不扩大 Helper 命令白名单的前提下打通安装/更新/卸载闭环，风险边界可静态检查。
- 正面：Compose 内容与票据摘要绑定，TOCTOU 替换会被 Helper 拒绝；项目名不可碰撞。
- 负面：不支持需 `build`、`env_file`、bind mount、自定义网络/端口 80 等高级 Compose 的应用。
- 负面：Catalog 信任根仍是管理员可控的本地目录，未来接入外部 Git 仓库仍需 ADR-0014 的签名链。
