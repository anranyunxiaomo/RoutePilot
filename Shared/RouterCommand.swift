//
//  RouterCommand.swift
//  StaticRouteHelper
//

import Foundation

// MARK: - GatewayType

/// Describes how the gateway for a route is specified.
enum GatewayType: String, Codable, CaseIterable {
    /// The gateway is an IPv4 address (e.g. "192.168.1.1").
    case ipAddress
    /// The gateway is a network interface name (e.g. "en0").
    case interface
}

// MARK: - RouteWriteRequest

/// XPC message sent from the main app to the Helper to add or remove a route via PF_ROUTE socket.
struct RouteWriteRequest: Codable {
    let network: String
    let mask: String
    let gateway: String
    let gatewayType: GatewayType
    let add: Bool
}

// MARK: - RouteWriteReply

/// XPC reply returned by the Helper after a PF_ROUTE socket write attempt.
struct RouteWriteReply: Codable {
    let success: Bool
    let errorMessage: String?
}

// MARK: - IPv4 CIDR Shared Helpers

/// IPv4 网段掩码计算与主机位归一化纯工具函数（供主应用与 RouteHelper 共享）
enum IPv4CIDRUtils {
    /// 将 IPv4 点分十进制字符串解析为 UInt32
    static func parseIPv4(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard let byte = UInt32(part), byte <= 255 else { return nil }
            value = (value << 8) | byte
        }
        return value
    }

    /// 将 UInt32 格式化为 IPv4 点分十进制字符串
    static func formatIPv4(_ value: UInt32) -> String {
        "\((value >> 24) & 0xFF).\((value >> 16) & 0xFF).\((value >> 8) & 0xFF).\(value & 0xFF)"
    }

    /// 根据 CIDR 前缀长度计算 UInt32 掩码
    static func maskValue(for prefixLength: Int) -> UInt32? {
        guard prefixLength >= 0, prefixLength <= 32 else { return nil }
        return prefixLength == 0 ? 0 : (~UInt32(0) << (32 - prefixLength))
    }

    /// 根据 CIDR 前缀长度计算点分十进制子网掩码（如 24 -> "255.255.255.0"）
    static func maskString(for prefixLength: Int) -> String {
        guard let mask = maskValue(for: prefixLength) else { return "0.0.0.0" }
        return formatIPv4(mask)
    }

    /// 将任意 IPv4 地址按前缀长度做按位与归一化，清除非零主机位（如 "20.70.16.204", 24 -> ("20.70.16.0", "255.255.255.0")）
    static func normalizeNetwork(ip: String, prefixLength: Int) -> (network: String, mask: String)? {
        guard let ipVal = parseIPv4(ip), let maskVal = maskValue(for: prefixLength) else { return nil }
        return (formatIPv4(ipVal & maskVal), formatIPv4(maskVal))
    }

    /// 判断目标网段 (targetIP, targetMask) 与另一网段 (otherIP, otherMask) 是否存在交集
    static func subnetsOverlap(ipA: String, maskA: String, ipB: String, maskB: String) -> Bool {
        guard let a = parseIPv4(ipA), let ma = parseIPv4(maskA),
              let b = parseIPv4(ipB), let mb = parseIPv4(maskB) else {
            return false
        }
        let commonMask = ma & mb
        return (a & commonMask) == (b & commonMask)
    }

    /// 解析单个 IPv4 或 CIDR 字符串（如 "20.70.16.204" -> ("20.70.16.204", 32)，"20.70.0.0/16" -> ("20.70.0.0", 16)）
    static func parseCIDR(_ raw: String) -> (network: String, prefixLength: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count == 1 {
            guard parseIPv4(trimmed) != nil else { return nil }
            return (trimmed, 32)
        }
        guard parts.count == 2,
              let prefix = Int(parts[1]), prefix >= 0, prefix <= 32,
              let norm = normalizeNetwork(ip: String(parts[0]), prefixLength: prefix) else {
            return nil
        }
        return (norm.network, prefix)
    }

    /// 判断 IPv4 数值是否落入指定网段内
    static func contains(ip: UInt32, network: String, prefixLength: Int) -> Bool {
        guard let net = parseIPv4(network), let mask = maskValue(for: prefixLength) else {
            return false
        }
        return (ip & mask) == (net & mask)
    }

    /// 将点分十进制连续子网掩码转换为 CIDR 前缀长度（如 "255.255.255.0" -> 24）
    static func prefixLength(forMask mask: String) -> Int? {
        guard let val = parseIPv4(mask) else { return nil }
        for prefix in 0...32 {
            if maskValue(for: prefix) == val { return prefix }
        }
        return nil
    }
}

// MARK: - TunProxyRequest / TunProxyReply

/// 透明代理需要写入 utun 网卡的单个目标网段
struct TunRouteTarget: Codable, Hashable {
    let network: String
    let mask: String
}

/// 单个 tun2socks 虚拟网卡实例规格（按上游代理端点与物理出口网卡隔离）
struct TunInstanceSpec: Codable, Hashable {
    /// 虚拟网卡名，如 "utun88"
    let device: String
    /// 本端点对点 IP，如 "198.19.250.1"
    let localIP: String
    /// 对端网关 IP，如 "198.19.250.2"
    let peerIP: String
    /// 上游代理 URL，如 "socks5://172.20.10.1:1082"
    let proxyURL: String
    /// 物理出口网卡 BSD 名称（如 "en8"），为空则由系统路由决定
    let outboundInterface: String
    /// 归属该实例接管的目标网段列表
    let routes: [TunRouteTarget]
}

/// XPC 请求：由 RouteHelper 托管一组 tun2socks 虚拟网卡并自动下发/撤回路由
struct TunProxyRequest: Codable {
    let start: Bool
    let binaryPath: String
    let instances: [TunInstanceSpec]
}

/// XPC 响应：tun2socks 启停结果
struct TunProxyReply: Codable {
    let success: Bool
    let errorMessage: String?
}

/// XPC 请求：通过特权助手调整 macOS 网络服务优先级（将外网主出口网卡置顶）
struct ServiceOrderRequest: Codable {
    let orderedServices: [String]
}

/// XPC 响应：网络服务优先级调整结果
struct ServiceOrderReply: Codable {
    let success: Bool
    let errorMessage: String?
}

/// XPC 请求：通过特权助手原子设置指定网络服务的系统代理绕过列表（ExceptionsList）
struct ProxyBypassRequest: Codable, Sendable {
    let service: String
    let domains: [String]
}

/// XPC 响应：系统代理绕过列表同步结果
struct ProxyBypassReply: Codable, Sendable {
    let success: Bool
    let errorMessage: String?
}

/// 企业内网 Split DNS 规则条目（写入 macOS 原生 /etc/resolver/<domain>）
struct SplitDNSResolverEntry: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    var domain: String
    var nameservers: [String]
    var enabled: Bool = true
    var note: String = ""
}

/// XPC 请求：原子同步受管 /etc/resolver/<domain> 文件
struct SplitDNSSyncRequest: Codable {
    let entries: [SplitDNSResolverEntry]
}

/// XPC 响应：Split DNS 同步结果
struct SplitDNSSyncReply: Codable {
    let success: Bool
    let appliedDomains: [String]
    let errorMessage: String?
}
