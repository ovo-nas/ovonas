# ADR-0014：Catalog 信任模型

- 状态（Status）：accepted
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §8、§19-11、§19-12；ADR-0015

## Context（背景）

应用商店以 Git 仓库形式分发 Compose 定义。GitHub 上的内容默认不可信：
仓库可能被接管、维护者可能误合并、tag 可以被强制移动。
而 Compose 文件不是"无害的 YAML"——`privileged: true`、挂载 Docker Socket、
`network_mode: host`、`cap_add` 都能把容器变成事实上的 root。

如果 ovoNAS 直接 `docker compose up` 一个刚拉下来的仓库，等于把主机交给陌生人。

## Decision（决策）

- **v1 强制 GPG commit 验签**：只接受由已信任密钥签名的 commit；
  信任根随 Core 分发，社区/自定义仓库的密钥必须显式导入并**人工确认指纹**（TOFU）；
  支持密钥过期与吊销检查。
- **固定 commit**：预览、确认、部署使用同一个 commit SHA，禁止"预览时是 A、部署时是 B"。
- **风险预检**：解析**最终** Compose（含变量展开、`.env`、多文件合并），检测
  `privileged`、`host network`、`host PID`、`cap_add`、`security_opt`、设备映射、
  Docker Socket 挂载、宿主机目录挂载、关闭隔离的配置，逐项展示并由用户确认。
- **禁止执行仓库内脚本**：`app.yaml` 只描述元数据；不运行 `install.sh`、不执行
  `pre_start` 钩子。
- **Schema 最小化**：`app.yaml` + `schema_version: 1`，未知字段忽略，
  `ui:` 段预留但不渲染（v1 只做原始 Compose 编辑）。
- **发布签名密钥与 catalog 密钥分开**（见 ADR-0015），避免一把密钥同时签二进制与目录。

## Consequences（后果）

- 正面：供应链攻击需要先拿到被信任的私钥，而不是只拿到仓库写权限。
- 正面：commit 固定消除了 TOCTOU；风险预检让"安装一个应用"变成可解释的决定。
- 负面：Catalog 维护者必须配置签名与密钥分发，社区门槛上升；
  v1 无法使用未签名仓库。
- 负面：密钥轮换、吊销列表、离线导入都需要运维流程与文档。
- 负面：风险预检只能发现已知模式，无法证明 Compose"安全"，仍需用户判断。

## Alternatives（替代方案）

1. **仅 HTTPS + 校验和**：否决。校验和来自同一个不可信源，无法证明作者身份。
2. **信任"官方仓库"整体**：否决。仓库被接管时，所有应用同时失守；
   签名到 commit 粒度才能把影响限制在单个提交。
3. **只允许官方审核过的应用**：否决。与"社区驱动"定位冲突，也无法扩展。
4. **用 OCI 镜像签名（cosign）替代**：部分采纳。镜像签名解决镜像来源，
   但 Compose 定义本身仍需签名，二者互补而非替代。
5. **在沙箱里执行安装脚本**：否决。容器内执行安装脚本仍可逃逸或破坏宿主；
   直接禁止脚本最简单可靠。
6. **自动跟随分支最新**：否决。内容随时变化，审计无法复现。

## 参考

- `ovonas.md` §8.3、§19-12
- 将来的 `crates/ovonas-core` catalog 模块
