//
//  RouteUtils.swift
//  StaticRouteHelper
//
//  共享路由实用函数与命令行解析工具，供 RouteStateCalibrator 和视图层复用。
//

import Foundation

/// 将 netstat / PF_ROUTE 输出的目标地址规范化为完整 IPv4 点分十进制表示。
///
/// 内核路由表中网段地址会省略末尾连续的 ".0"，例如：
/// - "192.168.3"  → "192.168.3.0"
/// - "10.0"       → "10.0.0.0"
/// - "10.0.0.0"   → "10.0.0.0"（不变）
///
/// - Parameter destination: 原始目标地址字符串
/// - Returns: 补齐到 4 段的点分十进制地址字符串
func normalizeIPv4Destination(_ destination: String) -> String {
    let parts = destination.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count < 4 else { return destination }
    let missing = 4 - parts.count
    return destination + String(repeating: ".0", count: missing)
}

/// 解析后的静态路由命令结构
struct ParsedRouteCommand {
    let network: String
    let prefixLength: Int
    let gatewayType: GatewayType
    let gateway: String
}

/// 将点分十进制子网掩码转换为 CIDR 前缀长度（如 "255.255.255.0" → 24）
private func prefixLengthFromMask(_ mask: String) -> Int? {
    guard let value = IPv4CIDRUtils.parseIPv4(mask) else { return nil }
    if value == 0 { return 0 }
    let inverted = ~value
    guard (inverted & (inverted + 1)) == 0 else { return nil }
    return value.nonzeroBitCount
}

/// 智能解析常见静态路由命令（支持 macOS `route`、Linux `ip route`、Windows `route add`）
func parseRouteCommand(_ raw: String) -> ParsedRouteCommand? {
    let tokens = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    guard !tokens.isEmpty else { return nil }

    var network: String?
    var prefixLength: Int = 32
    var gatewayType: GatewayType = .ipAddress
    var gateway: String?

    var i = 0
    while i < tokens.count {
        let token = tokens[i]
        let lower = token.lowercased()

        if ["sudo", "route", "-n", "-v", "add", "change", "ip", "-net", "-host"].contains(lower) {
            i += 1
            continue
        }
        if (lower == "-netmask" || lower == "mask") && i + 1 < tokens.count {
            if let len = prefixLengthFromMask(tokens[i + 1]) {
                prefixLength = len
            }
            i += 2
            continue
        }
        if (lower == "-interface" || lower == "dev") && i + 1 < tokens.count {
            gatewayType = .interface
            gateway = tokens[i + 1]
            i += 2
            continue
        }
        if (lower == "-gateway" || lower == "via") && i + 1 < tokens.count {
            gatewayType = .ipAddress
            gateway = tokens[i + 1]
            i += 2
            continue
        }

        if network == nil {
            if token.contains("/") {
                let parts = token.split(separator: "/", maxSplits: 1).map(String.init)
                if parts.count == 2,
                   RouteValidator.isValidIPv4(parts[0]),
                   let len = Int(parts[1]),
                   RouteValidator.isValidPrefixLength(len) {
                    network = parts[0]
                    prefixLength = len
                    i += 1
                    continue
                }
            } else if RouteValidator.isValidIPv4(token) {
                network = token
                i += 1
                continue
            }
        } else if gateway == nil {
            if RouteValidator.isValidIPv4(token) {
                gatewayType = .ipAddress
                gateway = token
                i += 1
                continue
            } else if RouteValidator.isValidGatewayOrInterface(token) {
                gatewayType = .interface
                gateway = token
                i += 1
                continue
            }
        }

        i += 1
    }

    guard let net = network, let gw = gateway else { return nil }
    return ParsedRouteCommand(network: net, prefixLength: prefixLength, gatewayType: gatewayType, gateway: gw)
}

/// 解析后的系统代理命令结构
struct ParsedProxyCommand {
    let service: String
    let host: String
    let port: Int
    let protocols: Set<String>
}

/// 统一命令识别结果：静态路由 或 系统代理
enum ParsedRuleCommand {
    case route(ParsedRouteCommand)
    case proxy(ParsedProxyCommand)
}

/// 拆分带引号的命令行参数（支持 "iPhone USB"）
private func tokenizeShellLine(_ line: String) -> [String] {
    var result: [String] = []
    var current = ""
    var inQuotes: Character? = nil

    for ch in line {
        if let q = inQuotes {
            if ch == q {
                inQuotes = nil
            } else {
                current.append(ch)
            }
        } else if ch == "\"" || ch == "'" {
            inQuotes = ch
        } else if ch.isWhitespace {
            if !current.isEmpty {
                result.append(current)
                current = ""
            }
        } else {
            current.append(ch)
        }
    }
    if !current.isEmpty { result.append(current) }
    return result
}

/// 统一识别静态路由命令或 networksetup 系统代理命令（支持多行）
func parseRuleCommand(_ raw: String) -> ParsedRuleCommand? {
    let lines = raw.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    guard !lines.isEmpty else { return nil }

    // 1. 优先识别 networksetup 代理命令（支持粘贴 1~3 行）
    var proxyService: String?
    var proxyHost: String?
    var proxyPort: Int?
    var protocols: Set<String> = []

    for line in lines {
        let tokens = tokenizeShellLine(line)
        guard tokens.contains(where: { $0.lowercased() == "networksetup" }) else { continue }
        for idx in 0..<tokens.count {
            let flag = tokens[idx].lowercased()
            let proto: String?
            switch flag {
            case "-setwebproxy": proto = "http"
            case "-setsecurewebproxy": proto = "https"
            case "-setsocksfirewallproxy": proto = "socks"
            default: proto = nil
            }
            if let proto, idx + 3 < tokens.count, let port = Int(tokens[idx + 3]) {
                proxyService = tokens[idx + 1]
                proxyHost = tokens[idx + 2]
                proxyPort = port
                protocols.insert(proto)
            }
        }
    }

    if let svc = proxyService, let host = proxyHost, let port = proxyPort, !protocols.isEmpty {
        return .proxy(ParsedProxyCommand(service: svc, host: host, port: port, protocols: protocols))
    }

    // 2. 回退到静态路由命令解析
    if let parsedRoute = parseRouteCommand(lines[0]) {
        return .route(parsedRoute)
    }
    return nil
}
