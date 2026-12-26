# ADR-0025：网络配置 commit-confirm

- 状态（Status）：accepted
- 日期（Date）：2026-12-26
- 相关：ADR-0012、`docs/architecture.md` §5.2、`crates/ovonas-helper/src/network_config.rs`、`crates/ovonas-core/src/doh.rs`

## Context（背景）

ADR-0012 要求网络写操作必须走 commit-confirm，并在 120 秒内未确认时自动回滚，避免错误 IP/网关把管理员锁在远程访问之外。用户要求完善网络配置：网卡状态/速率/MTU、IPv4/IPv6 DHCP 或手动、网关/多网关、DNS 与 DoT/DoH、性能模式。

## Decision（决策）

- 仅 Administrator（`Permission::NetworkManage`）可写；`network.configure` 需要绑定完整 `NetworkConfig` 摘要的 `network.manage` 一次性票据，Core 与 Helper 两侧校验。
- Helper 生成 `systemd-networkd` 接口文件（`00-ovonas-<iface>.network`，优先于 netplan 生成的 `10-*`）、`systemd-resolved` drop-in、sysctl 性能 drop-in 与 `/etc/ovonas/network.json`，写入前快照全部受管文件；任何命令失败立即恢复快照。
- 应用后 120 秒内未确认则自动恢复快照并重载 networkd/resolved/sysctl；确认/手动回滚均经 API；Helper 启动时恢复残留的待确认/回滚中快照。
- DoT 由 systemd-resolved 原生支持（`DNS=IP#SNI` + `DNSOverTLS=yes`）。DoH 因 systemd-resolved 不支持，Core 在 `127.0.0.1:5353` 提供本地 DNS-over-HTTPS 代理，Helper 将 resolved 上游改为该回环端口；提供方固定为 Cloudflare/Google/Quad9（无自定义 URL，防止 SSRF）；Core 读取 `network.json` 热切换。
- 性能模式是受管 sysctl profile（balanced/throughput/low_latency），可用 BBR 时选用，否则回退 cubic。

## Consequences（后果）

- 正面：网络配置无需 SSH 即可完成；错误配置最迟 120 秒自动恢复；审计记录 `network.configure/confirm/rollback`。
- 负面：依赖 systemd-networkd 与 systemd-resolved（Debian 12 测试机默认）；DoH 需要 Core 进程在线并允许访问提供方 HTTPS；IPv6/DoT 证书校验依赖上游正确配置 SNI。
- 安全：Helper 命令白名单仅新增 `networkctl reload/reconfigure`、`resolvectl flush-caches`、`systemctl restart systemd-resolved.service`、`sysctl -p <固定受管文件>`；接口名/地址/网关/DNS/域/提供方均在 Helper 侧重新校验。
