//
//  SystemProxyExecutor.swift
//  StaticRouteHelper
//
//  系统代理执行器：负责防阻塞 PAC 脚本生成、Rust 观测中继串联、服务名到 BSD 网卡映射及代理开关同步。
//

import Foundation

/// 线程安全的代理规则值类型快照，供后台线程执行 networksetup 与 PAC 生成，杜绝主线程卡顿
@available(macOS 14, *)
struct ProxyRuleSnapshot: Sendable {
    let isProxyRule: Bool
    let isSplitProxy: Bool
    let proxyService: String
    let gateway: String
    let proxyPort: Int
    let proxyUsesSOCKS: Bool
    let proxyUsesHTTP: Bool
    let proxyUsesHTTPS: Bool
    let proxyTargetList: [String]
    let proxyIPRouteTargets: [TunRouteTarget]

    @MainActor
    init(_ rule: RouteRule) {
        self.isProxyRule = rule.isProxyRule
        self.isSplitProxy = rule.isSplitProxy
        self.proxyService = rule.proxyService
        self.gateway = rule.gateway
        self.proxyPort = rule.proxyPort
        self.proxyUsesSOCKS = rule.proxyUsesSOCKS
        self.proxyUsesHTTP = rule.proxyUsesHTTP
        self.proxyUsesHTTPS = rule.proxyUsesHTTPS
        self.proxyTargetList = rule.proxyTargetList
        self.proxyIPRouteTargets = rule.proxyIPRouteTargets
    }
}

@available(macOS 14, *)
enum SystemProxyExecutor {
    private static let cacheLock = NSLock()
    private static var cachedMap: [String: String] = [:]
    private static var cachedMapTimestamp: TimeInterval = 0

    /// 带 3 秒短缓存的硬件服务 -> BSD 网卡映射，供主线程高频状态对账零阻塞调用
    static func cachedHardwarePortDeviceMap() -> [String: String] {
        let now = Date().timeIntervalSince1970
        cacheLock.lock()
        if !cachedMap.isEmpty, now - cachedMapTimestamp < 3.0 {
            let copy = cachedMap
            cacheLock.unlock()
            return copy
        }
        cacheLock.unlock()

        let fresh = hardwarePortDeviceMap()
        cacheLock.lock()
        cachedMap = fresh
        cachedMapTimestamp = now
        cacheLock.unlock()
        return fresh
    }

    @discardableResult
    static func runNetworkSetup(_ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        // 先并发读取 stdout/stderr 再 waitUntilExit，杜绝 64KB Pipe 缓冲区死锁
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            throw NSError(domain: "SystemProxyExecutor", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? out : err
            ])
        }
        return out
    }

    static func listNetworkServices() -> [String] {
        let native = SystemNetworkConfigReader.listNetworkServices()
        if !native.isEmpty { return native }
        guard let output = try? runNetworkSetup(["-listallnetworkservices"]) else { return [] }
        return output
            .components(separatedBy: .newlines)
            .dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("*") }
    }

    /// 解析网络服务名称到底层 BSD 网卡设备名的映射表（优先零子进程 SCPreferences，失败再降级 CLI）
    static func hardwarePortDeviceMap() -> [String: String] {
        let native = SystemNetworkConfigReader.hardwarePortDeviceMap()
        if !native.isEmpty { return native }
        guard let output = try? runNetworkSetup(["-listnetworkserviceorder"]) else { return [:] }
        var result: [String: String] = [:]
        var pendingService: String?

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("("), let closeIdx = line.firstIndex(of: ")") {
                let afterParen = line[line.index(after: closeIdx)...].trimmingCharacters(in: .whitespaces)
                if line.contains("Device:"), let devRange = line.range(of: "Device:") {
                    let tail = line[devRange.upperBound...]
                        .replacingOccurrences(of: ")", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    if let svc = pendingService, !tail.isEmpty {
                        result[svc] = tail
                    }
                    pendingService = nil
                } else if !afterParen.isEmpty && !afterParen.hasPrefix("*") {
                    pendingService = afterParen
                }
            }
        }
        return result
    }

    /// 生成防阻塞 PAC 脚本（直连上游代理并附带第三方代理/直连兜底，严禁调用同步 dnsResolve）
    static func generatePACScript(for rules: [ProxyRuleSnapshot], fallbackProxy: (host: String, port: String)? = nil) -> String {
        var ipChecks: [String] = []
        var domainChecks: [String] = []

        for rule in rules where rule.isSplitProxy {
            let proxyEndpoint = "\(rule.gateway):\(rule.proxyPort)"
            var directives: [String] = []
            if rule.proxyUsesSOCKS {
                directives.append("SOCKS5 \(proxyEndpoint)")
                directives.append("SOCKS \(proxyEndpoint)")
            }
            if rule.proxyUsesHTTP || rule.proxyUsesHTTPS {
                directives.append("PROXY \(proxyEndpoint)")
            }
            directives.append("DIRECT")
            let returnStmt = "return \"\(directives.joined(separator: "; "))\";"

            var ruleIPConds: [String] = []
            var ruleDomainConds: [String] = []

            for target in rule.proxyTargetList {
                let escaped = target
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                if target.contains("/") {
                    let parts = target.split(separator: "/", maxSplits: 1).map(String.init)
                    if parts.count == 2,
                       let prefix = Int(parts[1]),
                       let norm = IPv4CIDRUtils.normalizeNetwork(ip: parts[0], prefixLength: prefix) {
                        ruleIPConds.append("isInNet(host, \"\(norm.network)\", \"\(norm.mask)\")")
                    }
                } else if RouteValidator.isValidIPv4(target) {
                    ruleIPConds.append("host === \"\(escaped)\"")
                } else if target.contains("*") {
                    ruleDomainConds.append("shExpMatch(host, \"\(escaped)\")")
                } else {
                    ruleDomainConds.append("(host === \"\(escaped)\" || dnsDomainIs(host, \".\(escaped)\"))")
                }
            }

            if !ruleIPConds.isEmpty {
                ipChecks.append("    if (\(ruleIPConds.joined(separator: " || "))) { \(returnStmt) }")
            }
            if !ruleDomainConds.isEmpty {
                domainChecks.append("  if (\(ruleDomainConds.joined(separator: " || "))) { \(returnStmt) }")
            }
        }

        var lines: [String] = [
            "function FindProxyForURL(url, host) {",
            "  var isIPv4 = /^\\d{1,3}(\\.\\d{1,3}){3}$/.test(host);"
        ]
        let defaultReturn = fallbackProxy.map { "return \"PROXY \($0.host):\($0.port); DIRECT\";" } ?? "return \"DIRECT\";"
        if !ipChecks.isEmpty {
            lines.append("  if (isIPv4) {")
            lines.append(contentsOf: ipChecks)
            lines.append("    \(defaultReturn)")
            lines.append("  }")
        }
        if !domainChecks.isEmpty {
            lines.append(contentsOf: domainChecks)
        }
        // 严禁调用同步 dnsResolve(host)：避免在 Clash TUN + Fake-IP 环境下阻塞外网域名解析
        lines.append("  \(defaultReturn)")
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    static func serviceKey(for service: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let key = service.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
        return key.isEmpty ? "default" : key
    }

    /// 在后台线程异步同步指定网络服务的代理状态，彻底避免 networksetup 阻塞主线程 UI
    static func syncProxyStateAsync(for service: String, activeSnapshots: [ProxyRuleSnapshot]) async throws {
        try await Task.detached(priority: .userInitiated) {
            try syncProxyState(for: service, activeRules: activeSnapshots)
        }.value
    }

    /// 同步指定网络服务的代理状态及系统 Bypass 列表冲突规避（带第三方代理归属保护，绝不误杀 Clash/VPN）
    static func syncProxyState(for service: String, activeRules: [ProxyRuleSnapshot]) throws {
        guard !service.isEmpty else {
            throw NSError(domain: "SystemProxyExecutor", code: -1, userInfo: [NSLocalizedDescriptionKey: "未指定网络服务名称"])
        }

        // 仅当分流规则包含域名目标时才挂载系统 PAC；纯 IP/CIDR 分流完全交由独立 utun88 透明路由接管，0 触碰系统 PAC
        let pacSplitRules = activeRules.filter { rule in
            rule.isSplitProxy && rule.proxyTargetList.contains { IPv4CIDRUtils.parseCIDR($0) == nil }
        }
        let key = serviceKey(for: service)

        if !pacSplitRules.isEmpty {
            let port = try LocalPACServer.shared.ensureRunning()
            let fallbackProxy = ProxyBypassManager.activeThirdPartyManualProxy(service: service, runner: runNetworkSetup)
            let script = generatePACScript(for: pacSplitRules, fallbackProxy: fallbackProxy)
            LocalPACServer.shared.setScript(script, forServiceKey: key)

            ProxyBypassManager.reconcileForSplitRules(
                service: service,
                ipTargets: pacSplitRules.flatMap(\.proxyIPRouteTargets),
                rawTargetList: pacSplitRules.flatMap(\.proxyTargetList),
                runner: runNetworkSetup
            )
            // 仅关闭本应用自己曾设置的手动代理，绝不关闭 Clash Verge Rev 等第三方代理
            ProxyBypassManager.turnOffManagedManualProxiesIfOwned(service: service, runner: runNetworkSetup)

            let version = Int(Date().timeIntervalSince1970 * 1000)
            let pacURL = "http://127.0.0.1:\(port)/\(key).pac?srh=1&v=\(version)"
            try runNetworkSetup(["-setautoproxyurl", service, pacURL])
            try runNetworkSetup(["-setautoproxystate", service, "on"])
        } else {
            ProxyBypassManager.restoreIfSnapshotted(service: service, runner: runNetworkSetup)
            ProxyBypassManager.turnOffManagedAutoProxyIfOwned(service: service, serviceKey: key, runner: runNetworkSetup)
            ProxyBypassManager.turnOffManagedManualProxiesIfOwned(service: service, runner: runNetworkSetup)
        }
    }
}
