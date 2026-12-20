# ADR-0021：应用运行时与本地 Compose Catalog（v1）

- 状态（Status）：superseded（运行时探测/控制部分由 ADR-0022 取代；本地 Catalog 与风险预审仍有效）
- 日期（Date）：2026-12-15
- 相关：`ovonas.md` §7、§8；ADR-0014、ADR-0015

## Context（背景）

应用生态需要同时处理运行时探测、容器列表、Catalog 元数据、Compose 风险与
部署。Docker Socket 近似 root 权限，Core 不能直接访问；Catalog 的 Git 拉取、
多仓库优先级与签名属于更大的独立问题。

## Decision（决策）

**先落只读运行时探测与本地 Catalog，部署执行器后补。**

- Helper 只执行**编译期固定**的只读 Docker 命令：
  `docker version --format ...`、`docker compose version --short`、
  `docker ps -a --format '{{json .}}'`；不接收调用方参数，不执行 start/stop/exec。
- Core 暴露：
  - `GET /api/v1/runtime`：installed / running / version / compose / socket；
  - `GET /api/v1/runtime/containers`：容器列表；`app_id` 从 `ovonas.app` 标签解析；
  - `POST /api/v1/runtime/install`：当前明确返回 `runtime.install_unsupported`。
- Catalog v1 读取 `[apps].catalog_dir` 下的本地目录：
  - 递归查找 `app.yaml`（`schema_version: 1`）；
  - `compose.yaml` / `README.md` 一起返回；
  - 解析失败只跳过该应用；
  - Compose 风险扫描（privileged / host network / host PID / cap_add /
    docker.sock / 敏感路径）在详情接口返回，仅作提示。
- `POST /apps/{id}/install` 明确返回 `app.install_unsupported`，避免“接口假装
  成功但实际没部署”。

## Consequences（后果）

- 正面：Docker 页可以真实显示运行时与容器；Store 页可以浏览本地 Catalog、
  Compose 与风险；
- 正面：没有 Docker 时其余功能不受影响；
- 负面：安装/更新/卸载仍需 Compose 执行器、Task 集成与 `apps` 状态表；
- 负面：Catalog 暂不支持 Git 拉取、多仓库优先级、GPG 验签（ADR-0014/0015）。

## Alternatives（替代方案）

1. **Core 直接调用 Docker Socket**：否决。违反“Core 不持有特权、不直接碰
   宿主资源”的边界，且 Socket 权限近似 root。
2. **Helper 暴露任意 `docker` 子命令**：否决。等价于给 Core root shell；
   只允许固定只读参数。
3. **一次性做完整 Git Catalog**：暂缓。先把元数据/DTO/前端契约跑通，
   再引入仓库管理与签名信任链。

## 参考

- `crates/ovonas-helper/src/runtime.rs`
- `crates/ovonas-core/src/api/runtime.rs`
- `crates/ovonas-core/src/catalog.rs`
- `crates/ovonas-core/src/api/apps.rs`
