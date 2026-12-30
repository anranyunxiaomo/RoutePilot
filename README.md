# 静态路由助手 (RoutePilot)

macOS 原生双场景企业内网定向接入中枢（`com.anran.routepilot`），基于纯 Swift 打造，支持 **物理直连（L3 静态路由）** 与 **跳板分流（TUN / PAC 定向代理）** 双通道无缝共存，绝不干扰 Clash / VPN 公网流量。

## 核心能力

- **物理直连（L3 静态路由）**：通过 Privileged Helper 直接写入 macOS `PF_ROUTE` 内核路由表，支持 IP 网关与物理网卡接口，配合 `PureL3RouteGuard` 抵御第三方 TUN 覆盖。
- **跳板分流（定向代理）**：纯 IP/CIDR 定向规则由独占 `utun88~95` + `tun2socks --interface` 透明转发（零触碰系统 PAC/代理开关）；含域名规则自动挂载本地回环 PAC 并回退第三方代理。
- **同网段双通道互斥与热插拔切换**：同一网段（如 `20.70.0.0/16`）的物理直连与跳板分流自动先停后启防冲突；支持按分组优先级 + 代理端口 300ms 就绪预检自动热插拔切换。
- **零干扰 VPN / Clash 共存**：基于 `SystemConfiguration.framework`（`SCDynamicStore`）实时守护系统代理 `ExceptionsList`，无权限时自动经 root Helper 特权兜底；提供第三方 TUN 只读建议排除段一键复制。
- **企业内网 Split DNS 与轻量观测**：托管 `/etc/resolver/<domain>`（内置 `timeout 2` 与 HTTP-only TUN 精准防黑洞）；提供原生 64 位接口实时吞吐与按需 `libproc` 内网活跃连接透视弹窗。

## 系统要求

- macOS 14.0+（Apple Silicon / Intel）

## 本地构建与打包

```bash
# 运行核心纯逻辑单元测试
./scripts/test-core.sh

# 一键构建纯 Swift Release 应用、Privileged Helper 并完成签名打包
./scripts/package-app.sh
```

打包完成后，将在项目根目录生成 `静态路由助手.app` 与发布压缩包。

### 可选：固定本地自签证书（重打包 0 重装 Helper）

在「钥匙串访问 → 证书助理 → 创建证书」中创建一张名称为 `RoutePilot Local Dev`、类型为「代码签名」的自签证书后，`./scripts/package-app.sh` 将自动优先使用该证书签名（也可通过 `SIGN_IDENTITY="证书名" ./scripts/package-app.sh` 指定），后续无论重打包多少次均无需重新授权 Helper。
