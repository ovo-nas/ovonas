# ADR-0008：前端技术栈与交付方式

- 状态（Status）：accepted
- 日期（Date）：2026-12-09
- 相关：`ovonas.md` §19-3、§21.4；ADR-0007

## Context（背景）

管理界面是 P0 的最小闭环（登录页 + 系统信息页），P1 起会扩展到存储、用户、
任务与日志。界面需要大量表格、表单、实时状态与任务进度，团队希望：
类型安全、生态成熟、构建产物可以**直接由 Core 静态托管**。

NAS 上不应该为了跑 UI 而常驻 Node 进程：Node 运行时、依赖树与安全更新都是额外负担。

## Decision（决策）

- **React + TypeScript + Vite** 构建 SPA，数据层用 **TanStack Query**；
- 构建产物（`web/dist`）随 Core 发布，安装到 `/usr/lib/ovonas/web`，由 Core 静态托管；
- SPA 回退：非 `/api/` 路径回落到 `index.html`；`index.html` 不缓存，带 hash 的资源长缓存；
- 开发时 Vite dev server 代理 `/api` 到本地 Core，避免 CORS 与 Cookie 跨域问题；
- API 类型由 OpenAPI 生成（或至少手工对齐 `common` 的结构），不手写重复类型；
- 前端 CI 只在 `web/**` 变更时触发（见 `.github/workflows/web.yml`）。

## Consequences（后果）

- 正面：构建产物是纯静态文件，Core 不需要 Node，攻击面与运维负担都小。
- 正面：TanStack Query 统一处理缓存、失效与重试，任务进度可"SSE 推送 + 查询兜底"。
- 负面：需要维护一条前端构建链（Node 22、lockfile、依赖审计），CI 时间增加。
- 负面：版本耦合——前端与 Core 同版本发布，旧前端配新 API 只能靠 `/api/v1` 兼容。
- 负面：SPA 回退若配置不当会把 404 变成 200，需要明确只对导航路径回退。

## Alternatives（替代方案）

1. **Next.js / SSR**：否决。需要 Node 常驻，违背"Core 单二进制 + 静态资源"的交付模型；
   管理界面也没有 SEO 需求。
2. **服务端模板（Askama/Tera + htmx）**：否决。交互复杂度（任务进度、批量选择）会迅速上升，
   且前后端类型无法共享。
3. **Svelte/Vue**：技术上可行，否决原因是生态与团队熟悉度；
   组件库、表格与图表方案在 React 侧更成熟。
4. **桌面客户端 / Electron**：否决。与"浏览器访问管理界面"的产品形态冲突，且明显更重。
5. **前端独立部署（Nginx）**：否决。多一个需要配置 TLS、反向代理与版本对齐的组件；
   静态资源随 Core 发布最省事。

## 参考

- `web/`（源码与构建配置）
- `crates/ovonas-common/src/config.rs`（`WebConfig.dist_dir`、`dev_origins`）


---

## 实施状态（2026-12-18）

前端已从 P0 最小闭环扩展为完整 Demo UI：文件管理、回收站、共享、Docker 运行时探测、应用 Catalog、存储池全生命周期、用户与设置子页（关于/日志/用户/存储）；并新增全宽工作区、自定义下拉、右键菜单、拖拽、框选、快捷键、撤销栈与全局右下角任务提示。详见 `web/README.md`。
