<div align="center">

# RoutePilot（静态路由助手）

**macOS 极简双网分流工具 — 公网自由冲浪，内网精准直达，与 Clash / VPN 和平共处**

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-007AFF?style=flat-square&logo=apple)](https://github.com/anranyunxiaomo/RoutePilot/releases/latest)
[![Download](https://img.shields.io/badge/下载最新版本-v1.0.0-34C759?style=flat-square)](https://github.com/anranyunxiaomo/RoutePilot/releases/latest)
[![Swift](https://img.shields.io/badge/纯原生-Swift-F05138?style=flat-square&logo=swift)](https://github.com/anranyunxiaomo/RoutePilot)
[![License](https://img.shields.io/badge/License-Apache--2.0-blue?style=flat-square)](./LICENSE)

[下载安装](#-下载与安装) · [功能亮点](#-核心亮点) · [快速上手](#-3-分钟上手) · [常见问题](#-常见问题) · [源码构建](#-从源码构建)

</div>

---

## 💡 它解决什么问题？

在公司或政企内网办公时，你一定遇到过这些头疼事：

- **插上网线，公网就断** —— 接上内网网线后浏览器打不开外网，只能拔网线或反复敲 `route` 命令。
- **开了 Clash / VPN，内网就超时** —— 代理软件把公司内网 IP 一起拦走了，开代理上不了内网、关代理上不了外网。
- **出差/居家没网线** —— 离开工位后只能靠手机热点或跳板代理进内网，每次切来切去极容易冲突。
- **内网域名打不开** —— 公司内部 Git、OA 域名解析不到，改系统 DNS 又会拖慢公网。

**RoutePilot 只做一件事：精准接管你指定的内网地址，公网和你的 VPN 该怎么走还怎么走，绝不越界干扰。**

---

## ✨ 核心亮点

- **🔌 物理直连（工位插网线）**  
  Wi-Fi 继续负责公网和 Clash/VPN，公司网线（USB 网卡）只跑指定的内网网段，插上即通，告别命令行。
- **📱 跳板分流（外出连手机/代理）**  
  没有网线时，指定内网网段走 iPhone USB 或跳板机代理，**不改系统全局代理**，公网软件完全无感。
- **🛡️ 零干扰 Clash / VPN 共存**  
  自动把生效的内网网段加入系统代理绕过列表，**绝不修改你的 Clash/VPN 配置**，浏览器和桌面软件访问内网直通不卡顿。
- **⚡ 智能防误切与热插拔**  
  同一网段同时配了「网线直连」和「手机跳板」时自动互斥防冲突：工位有网线永远优先直连；手机没插线或代理没开，绝不会瞎切。
- **🌐 企业内网专属 DNS**  
  配置公司域名后缀（如 `corp.internal`），仅对内网域名走公司 DNS，不影响公网与代理分流。
- **👀 实时网速与连接透视**  
  卡片实时显示各网卡速率；点开规则即可看到当前是哪个软件（浏览器、数据库工具、终端等）正在访问内网，排查问题一目了然。

---

## 📥 下载与安装

1. 前往 [**Releases 页面**](https://github.com/anranyunxiaomo/RoutePilot/releases/latest) 下载 **`RoutePilot-1.0.0-macOS.zip`**。
2. 解压后，将 **`静态路由助手.app`** 拖入「应用程序（`/Applications`）」文件夹。
3. 首次打开若 macOS 提示「未验证开发者」或「已损坏」，在终端运行一行命令解除隔离即可：
   ```bash
   xattr -cr /Applications/静态路由助手.app
   ```

> **系统要求**：macOS 14.0 (Sonoma) 及以上（Apple Silicon）。

---

## 🚀 3 分钟上手

### 第 1 步：启用路由助手
打开应用 → 进入 **设置 → 通用** → 点击安装 **特权路由助手**，按提示在 macOS「系统设置 → 登录项与扩展」中允许即可（用于免密读写系统路由表）。

### 第 2 步：确认主出口并添加规则
- 在主界面顶部确认你的公网网卡（如 `Wi-Fi`）已标记为 **主出口**。
- 点击 **双网向导**（推荐）或 **+ 新增规则**，填入公司内网网段（例如 `20.70.0.0/16`）和对应的内网网卡/网关。

### 第 3 步：打开开关，即刻生效
打开规则右侧开关，顺手点亮 **自启 ⚡** 图标——以后开机、唤醒或重新插上网线时，内网通道都会自动恢复。

---

## ❓ 常见问题

<details>
<summary><b>1. 我同时开着 Clash Verge Rev（TUN 模式），需要额外配置吗？</b></summary>

- **系统代理模式**：开箱即用，RoutePilot 会自动把生效的内网网段加入绕过列表。
- **TUN 增强模式**：建议在 Clash 配置的 `tun.route-exclude-address` 中加上你的内网网段（例如 `20.70.0.0/16`），让内网流量直接走系统直连路由，彻底避免和 TUN 抢流量。
</details>

<details>
<summary><b>2. 同时配了网线直连和手机代理分流，会不会乱切换？</b></summary>

不会。内置三重防误切保护：
1. 绑定的网卡没插线时，不会自动激活。
2. 代理分流自启前会先快速检测代理端口是否在线，连不上就不启动。
3. 同一个内网网段下，物理网线直连永远优先于代理分流。
</details>

<details>
<summary><b>3. 退出软件后，会影响我原来的网络或 VPN 吗？</b></summary>

不会。RoutePilot 绝不修改你的第三方 VPN 配置文件，也不会篡改公网默认出口；退出时会自动清理临时代理通道。
</details>

---

## 🛠️ 从源码构建

<details>
<summary><b>点击展开开发者构建与签名说明</b></summary>

### 环境要求
- macOS 14.0+ / Xcode 15+
- 首次构建请先用 Xcode 打开 `RoutePilot.xcodeproj` 拉取 SPM 依赖包。
- （可选）如需启用场景二 TUN 代理分流，将 macOS arm64 版 `tun2socks` 放至 `Resources/Binaries/tun2socks`。

### 测试与一键打包
```bash
# 运行核心单元测试
./scripts/test-core.sh

# 一键测试、Release 编译并签名打包（产物输出到项目根目录）
./scripts/package-app.sh
```

### 可选：本地自签证书（重打包无需重装 Helper）
在「钥匙串访问 → 证书助理 → 创建证书」中创建一张名为 `RoutePilot Local Dev` 的「代码签名」证书，`./scripts/package-app.sh` 会自动优先使用该证书签名。

</details>

---

## 📄 开源协议

基于 [Apache License 2.0](./LICENSE) 开源，欢迎提 Issue 或 PR。
