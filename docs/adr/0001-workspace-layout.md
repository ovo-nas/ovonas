# ADR-0001：Workspace 与 6 crate 布局、依赖规则

- 状态（Status）：accepted；仓库形态由 ADR-0018 修正（2026-12-09）
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §16、§21.4；ADR-0003、ADR-0009

## Context（背景）

仓库最初规划了约 20 个模块，并留下了 `app/`、`Core/`、`Helper/` 等大小写混用的空目录。
这些目录既不对应进程边界，也不对应依赖方向，第一批代码就得决定"这段逻辑放哪"。
同时存在两个硬约束：

1. Core 以非特权用户 `nas` 运行，Helper 以 root 运行，两者是**不同信任域**；
2. Core 与 Helper 必须共享同一套 RPC 消息定义，否则两侧接口必然漂移。

模块拆得过细会带来循环依赖与空壳 crate；拆得过粗则会让特权代码与业务代码互相链接，
一次 `use` 就可能把 root 侧逻辑带进非特权进程。

## Decision（决策）

第一阶段固定 **6 个 crate**，全部位于 `crates/`，由 workspace 统一管理版本、edition 与 lint：

| crate | 职责 | 允许依赖 |
|---|---|---|
| `common` | 配置、错误模型、RPC 消息、任务/审计/权限类型 | 仅第三方库 |
| `rpc` | UDS 传输、`SO_PEERCRED`、帧、PAM 转发、票据校验 | `common` |
| `core` | API、会话、RBAC、业务编排、任务调度、Web 托管 | `common`、`rpc`、`storage` |
| `helper` | 白名单 RPC、设备安全策略、文件访问、审计 | `common`、`rpc`、`storage` |
| `cli` | `ovocli`，只走 Core API | `common` + HTTP 客户端 |
| `storage` | 设备/文件系统/挂载的纯逻辑与命令封装 | `common` |

上表是**允许依赖的上限**：当前实现可能更窄（例如 `storage` 暂未依赖 `common`），
但任何 crate 都不得超出该行范围。二进制名与 crate 名分离：
`ovonas-core`、`ovonas-helper`、`ovocli`。依赖规则写成五条不可协商的约束：

- `common` 不依赖任何业务 crate；
- `helper` 不依赖 `core`；
- `core` 不直接执行特权命令，一律 `rpc` → `helper`；
- `cli` 不依赖 `core`/`helper`/`rpc`，只能走 HTTP；
- 业务模块不反向依赖 `core`，需要能力时用 trait 注入。

`storage` 是例外：它是**纯逻辑**（解析 `lsblk`/`blkid` 输出、生成命令计划、判断系统盘），
不直接执行命令；执行权仍在 Helper。这样 Core 可以安全地做只读预览，而 Helper 复用同一套判定。

## Consequences（后果）

- 正面：进程边界与 crate 边界一一对应，`cargo tree` 就能审计信任域；
  `common` 成为唯一契约来源，RPC 两侧不会各写一份结构体。
- 正面：增量编译只重编受影响 crate，workspace lint 统一 `unsafe_code = "forbid"`。
- 负面：业务能力初期只能以模块形式塞进 `core`/`helper`，单个 crate 会变胖；
  将来跨进程复用（如独立的 `ovonas-pam`）需要再拆并补 ADR。
- 负面：`storage` 同时被 Core 与 Helper 依赖，必须保持"无副作用"，否则会破坏信任边界。

## Alternatives（替代方案）

1. **20 个细粒度 crate**：否决。多数 crate 初期只有几十行，编译单元碎片化、
   循环依赖风险高，且并不能带来实际的进程隔离。
2. **单一 crate、用 feature 区分**：否决。feature 不是安全边界，`helper` 的 root 代码
   会与 HTTP 栈链接在同一个二进制里，误用只隔一次 `use`。
3. **Core/Helper 分仓库**：否决。RPC 契约会出现版本漂移，CI 无法一次验证两侧兼容性；
   发布也要同步两个仓库，代价远大于收益。
4. **保留 `app/`、`Core/`、`Helper/` 旧目录**：否决。大小写混用在大小写不敏感的文件系统
   与打包脚本里会出问题，且目录名不对应任何真实边界。

## 参考

- `Cargo.toml`（workspace 成员、lints、依赖方向注释）
- 实际 crate 清单：`common` / `rpc` / `core` / `helper` / `cli` / `storage`
