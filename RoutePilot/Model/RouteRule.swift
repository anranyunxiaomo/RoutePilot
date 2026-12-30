//
//  RouteRule.swift
//  StaticRouteHelper
//

import Foundation
import SwiftData

/// 表示一条用户定义的静态路由规则
@available(macOS 14, *)
@Model
final class RouteRule {
    var id: UUID
    /// 目标网络地址，如 "192.168.4.0"
    var network: String
    /// CIDR 前缀长度，如 24（对应 255.255.255.0）
    var prefixLength: Int
    /// 路由方式：IP 网关 或 网络接口
    var gatewayType: GatewayType
    /// 网关 IP 地址（ipAddress 模式）或接口名称（interface 模式）
    var gateway: String
    /// 该路由是否已在系统路由表中生效（全局状态）
    var isActive: Bool
    /// 应用启动或网络恢复时是否自动激活
    var autoActivate: Bool = false
    /// 规则类型："route"（静态路由）或 "proxy"（系统代理）
    var ruleKindRaw: String = "route"
    /// 系统代理绑定的网络服务名称，如 "iPhone USB"、"Wi-Fi"
    var proxyService: String = ""
    /// 系统代理端口号，如 1082
    var proxyPort: Int = 1082
    /// 启用的代理协议（逗号分隔，如 "http,https,socks"）
    var proxyProtocolsRaw: String = "http,https,socks"
    /// 指定走代理的目标列表（支持 IP、CIDR、域名，逗号或换行分隔；留空表示全局代理）
    var proxyTargets: String = ""
    /// 所属路由分组（多对多）
    var groups: [RouteGroup]
    var createdAt: Date

    init(
        id: UUID = UUID(),
        network: String,
        prefixLength: Int,
        gatewayType: GatewayType,
        gateway: String,
        isActive: Bool = false,
        autoActivate: Bool = false,
        ruleKindRaw: String = "route",
        proxyService: String = "",
        proxyPort: Int = 1082,
        proxyProtocolsRaw: String = "http,https,socks",
        proxyTargets: String = "",
        groups: [RouteGroup] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.network = network
        self.prefixLength = prefixLength
        self.gatewayType = gatewayType
        self.gateway = gateway
        self.isActive = isActive
        self.autoActivate = autoActivate
        self.ruleKindRaw = ruleKindRaw
        self.proxyService = proxyService
        self.proxyPort = proxyPort
        self.proxyProtocolsRaw = proxyProtocolsRaw
        self.proxyTargets = proxyTargets
        self.groups = groups
        self.createdAt = createdAt
    }

    /// 是否为系统代理规则
    var isProxyRule: Bool { ruleKindRaw == "proxy" }

    /// 解析后的分流目标列表（为空表示全局代理）
    var proxyTargetList: [String] {
        proxyTargets
            .components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// 是否为指定目标分流代理（有效定向目标非空且不含 0.0.0.0/0）
    var isSplitProxy: Bool {
        isProxyRule && !proxyTargetList.isEmpty && !proxyTargetList.contains("0.0.0.0/0")
    }

    /// 是否为已下线的旧版全局代理规则（空目标或含 0.0.0.0/0）
    var isLegacyGlobalProxy: Bool {
        isProxyRule && !isSplitProxy
    }

    /// 分流目标中的域名项（非 IPv4 / CIDR）
    var proxyDomainTargets: [String] {
        proxyTargetList.filter { IPv4CIDRUtils.parseCIDR($0) == nil }
    }

    /// 代理规则是否包含 IP/CIDR 目标（走 utun 透明隧道）
    var hasIPProxyTargets: Bool {
        isProxyRule && !proxyIPRouteTargets.isEmpty
    }

    /// 代理规则是否包含域名目标（走本地 PAC 分流）
    var hasDomainProxyTargets: Bool {
        isProxyRule && !proxyDomainTargets.isEmpty
    }

    /// 是否为纯 IP/CIDR 透明分流规则（仅走 utun，0 触碰系统 PAC）
    var isPureCIDRProxy: Bool {
        isSplitProxy && hasIPProxyTargets && !hasDomainProxyTargets
    }

    /// 健康探活查询键：代理规则探测 TCP 端口（host:port），静态路由探测网关 IP
    var healthProbeKey: String {
        isProxyRule ? "\(gateway):\(proxyPort)" : gateway
    }

    /// 精准同网段互斥键集合（格式 "network/prefix"，用于物理直连与跳板分流自动互斥）
    var exactCIDRKeys: Set<String> {
        if !isProxyRule {
            guard let norm = IPv4CIDRUtils.normalizeNetwork(ip: network, prefixLength: prefixLength) else {
                return [cidrNotation]
            }
            return ["\(norm.network)/\(prefixLength)"]
        }
        return Set(proxyTargetList.compactMap { raw in
            guard let parsed = IPv4CIDRUtils.parseCIDR(raw), parsed.prefixLength > 0 else { return nil }
            return "\(parsed.network)/\(parsed.prefixLength)"
        })
    }

    var proxyProtocols: Set<String> {
        Set(proxyProtocolsRaw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }

    var proxyUsesHTTP: Bool { proxyProtocols.contains("http") }
    var proxyUsesHTTPS: Bool { proxyProtocols.contains("https") }
    var proxyUsesSOCKS: Bool { proxyProtocols.contains("socks") }

    /// tun2socks 默认回退代理地址（运行时会优先通过 SOCKS5 握手探测自动升级为 socks5://）
    var fallbackTunProxyURL: String {
        let scheme = proxyUsesSOCKS ? "socks5" : "http"
        return "\(scheme)://\(gateway):\(proxyPort)"
    }

    /// 从分流目标中提取所有 IPv4 单 IP 与 CIDR 网段（自动将非零主机位按掩码归一化，防内核路由失配）
    var proxyIPRouteTargets: [TunRouteTarget] {
        var results: [TunRouteTarget] = []
        for target in proxyTargetList {
            if target.contains("/") {
                let parts = target.split(separator: "/", maxSplits: 1).map(String.init)
                if parts.count == 2,
                   RouteValidator.isValidIPv4(parts[0]),
                   let prefix = Int(parts[1]),
                   RouteValidator.isValidPrefixLength(prefix),
                   let normalized = IPv4CIDRUtils.normalizeNetwork(ip: parts[0], prefixLength: prefix) {
                    // 排除代理网关自身所在单机，防止误填宽泛网段造成自身回环
                    if prefix == 32 && normalized.network == gateway { continue }
                    results.append(TunRouteTarget(network: normalized.network, mask: normalized.mask))
                }
            } else if RouteValidator.isValidIPv4(target), target != gateway {
                results.append(TunRouteTarget(network: target, mask: "255.255.255.255"))
            }
        }
        return results
    }

    /// 根据 prefixLength 计算子网掩码字符串（如 24 → "255.255.255.0"）
    var subnetMask: String {
        IPv4CIDRUtils.maskString(for: prefixLength)
    }

    /// CIDR 格式表示，如 "192.168.4.0/24"
    var cidrNotation: String {
        "\(network)/\(prefixLength)"
    }

    /// 用于向 /sbin/route 命令传递的网关类型参数（-gateway 或 -iface）
    var routeCommandGatewayFlag: String {
        gatewayType == .ipAddress ? "-gateway" : "-iface"
    }
}
