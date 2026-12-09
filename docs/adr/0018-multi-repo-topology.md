# ADR-0018：多仓库布局（超项目 + 子仓库）

- 状态（Status）：accepted（修正 ADR-0001 的仓库形态，保留其 crate 边界与依赖规则）
- 日期（Date）：2026-12-09
- 相关：ADR-0001、ADR-0008、ADR-0017；`ovonas.md` §16

## Context（背景）

ADR-0001 把 6 个 crate 放进一个 workspace、一个 Git 仓库。它很好地解决了"模块边界"，
但没有解决"发布边界"和"权限边界"：

- Core 与 Helper 属于不同信任域（非特权 / root），却共享同一条提交历史与 CI 权限；
- Web 使用完全不同的工具链（Node），放在同一个仓库里 CI 只能整体触发；
- 每个部件的发版节奏不同：Helper 的审计与策略改动远少于 Web；
- 社区贡献者通常只关心一个部件，单仓库会迫使他们面对整个 workspace 的构建成本。

产品决定：**ovoNAS 由多个小仓库组成**，统一放在 GitHub 组织
[`ovo-nas`](https://github.com/ovo-nas) 下，超项目只负责组合、文档与部署。

## Decision（决策）

采用 **超项目 + Git submodule**：

```text
ovo-nas/                       # 超项目 https://github.com/ovo-nas/ovonas
├── .gitmodules
├── Cargo.toml                 # workspace（仅供本地一把梭构建，不是发布物）
├── crates/
│   ├── ovonas-common/         # 子模块
│   ├── ovonas-rpc/            # 子模块
│   ├── ovonas-pam/            # 子模块（PAM 密码校验）
│   ├── ovonas-core/           # 子模块
│   ├── ovonas-helper/         # 子模块
│   ├── ovonas-cli/            # 子模块
│   └── ovonas-storage/        # 子模块
├── web/                       # 子模块 ovonas-web
├── deploy/                    # systemd / tmpfiles / PAM / 安装脚本
├── docs/                      # 规格审查与 ADR
└── ovonas.md
```

具体规则：

1. **每个部件一个仓库**，仓库名统一 `ovonas-<component>`；超项目仓库名 `ovonas`。
2. **每个仓库可独立构建**：`Cargo.toml` 自包含，不使用 `workspace = true` 继承。
3. **内部依赖用并列目录的 path 依赖**：`ovonas-core` 声明
   `ovonas-common = { path = "../ovonas-common" }`。子模块检出路径与独立检出布局一致，
   因此同一份 `Cargo.toml` 在超项目里和单独检出时都能构建。
4. **跨仓库对齐靠 Git tag**：约定 `v0.<minor>.<patch>`，先给被依赖仓库打 tag，
   再更新依赖方；确需锁定时改为 `git = "...", tag = "v0.1.0"`。
5. **超项目 workspace 只是本地便利**：`cargo check --workspace` 能一次构建所有 Rust 部件，
   但发布产物仍由各仓库自己的 CI 生成。
6. **部署资产与文档留在超项目**：它们描述的是"组合后的系统"，不属于任何单个部件。
7. **CI 分两层**：各仓库 CI 用 `actions/checkout` 把依赖仓库并列检出；超项目 CI 用
   `submodules: recursive` 做集成验证。

## Consequences（后果）

正面：

- 每个部件有独立历史、独立 CI、独立发布与独立访问控制；Helper 仓库可以要求更严格的评审。
- Web 的 Node 工具链与 Rust workspace 彻底解耦。
- 贡献者只 clone 自己关心的仓库即可（按 README 的并列目录布局）。

代价：

- 跨仓库改动需要"依赖仓库先合并/打 tag → 依赖方更新 pin"的两步流程；
- 子模块指针更新是超项目里的第二次提交，忘记更新会导致集成验证与部件不一致；
- `cargo update`、依赖审计等操作需要在各仓库分别执行（超项目 workspace 可缓解本地开发）；
- 独立检出必须遵守并列目录约定，否则 path 依赖解析失败。

## Alternatives（备选）

- **单仓库 monorepo**：构建最省心，但与本决策的前提（独立发布/权限/工具链）冲突，否决。
- **完全独立仓库 + 纯 git 依赖**：最"正确"，但在 tag 尚未发布、接口仍在日更的 P0 阶段
  会让本地联调频繁改动 manifest；等 API 稳定后再从 path 依赖切换到 tag 依赖。
- **发布到 crates.io**：`common` / `rpc` / `storage` 具备条件，但 P0 接口还会破坏性变化，
  暂缓；届时按 semver 发布，`core` / `helper` / `cli` 改为版本依赖。

## 迁移说明

- 七个 Rust 部件与 `ovonas-web` 各自初始化仓库并打 `v0.1.0` tag；
- 超项目通过 submodule 固定各部件提交；
- `.gitmodules` 指向 `https://github.com/ovo-nas/<repo>.git`，本地开发可用
  `tools/link-local-remotes.sh` 指向本地裸仓库，离线也能 `git submodule update`。
