//
//  RouteHealthInspector.swift
//  StaticRouteHelper
//
//  规则下一跳网关（ICMP）与代理端口（TCP）轻量并发探活 & 第三方 Clash / VPN 零侵入只读共存探测服务。
//

import Foundation
import Combine
import Darwin

@available(macOS 14, *)
enum GatewayHealthState: Equatable {
    case unknown
    case reachable(latencyMs: Int)
    case unreachable(reason: String)

    var isUnreachable: Bool {
        if case .unreachable = self { return true }
        return false
    }
}

@available(macOS 14, *)
struct CoexistenceInfo: Equatable {
    let thirdPartyProxyEndpoint: String?
    let thirdPartyTunInterface: String?
    let missingProxyBypassCIDRs: [String]
    let syncedProxyBypassSummary: String?
    let suggestedTunExcludeCIDRs: [String]

    var hasThirdPartyVPNOrProxy: Bool {
        thirdPartyProxyEndpoint != nil || thirdPartyTunInterface != nil
    }

    var hasMissingProxyBypass: Bool {
        thirdPartyProxyEndpoint != nil && !missingProxyBypassCIDRs.isEmpty
    }

    var hasThirdPartyTunWithActiveSubnets: Bool {
        thirdPartyTunInterface != nil && !suggestedTunExcludeCIDRs.isEmpty
    }

    /// 供用户一键复制粘贴至 Clash/Mihomo 配置的只读建议排除段（绝不主动修改任何第三方文件）
    var suggestedTunExcludeYAML: String {
        guard !suggestedTunExcludeCIDRs.isEmpty else { return "" }
        let items = suggestedTunExcludeCIDRs.map { "    - \($0)" }.joined(separator: "\n")
        return "tun:\n  route-exclude-address:\n\(items)"
    }

    var badgeText: String {
        if hasMissingProxyBypass { return "VPN 共存 · 需绕过" }
        if hasThirdPartyTunWithActiveSubnets { return "VPN 共存 · TUN" }
        return "VPN 共存"
    }

    var tooltipText: String {
        var parts: [String] = []
        if let ep = thirdPartyProxyEndpoint { parts.append("第三方系统代理 (\(ep))") }
        if let bypass = syncedProxyBypassSummary { parts.append("系统代理自动绕过：\(bypass)") }
        if hasMissingProxyBypass { parts.append("内网网段未绕过系统代理，点击开启自动绕过") }
        if let tun = thirdPartyTunInterface { parts.append("第三方 VPN TUN (\(tun))") }
        if hasThirdPartyTunWithActiveSubnets { parts.append("可点击复制建议 TUN 排除段 YAML") }
        return parts.joined(separator: "\n")
    }
}

@available(macOS 14, *)
@MainActor
final class RouteHealthInspector: ObservableObject {
    static let shared = RouteHealthInspector()

    @Published private(set) var gatewayHealth: [String: GatewayHealthState] = [:]
    @Published private(set) var coexistence = CoexistenceInfo(
        thirdPartyProxyEndpoint: nil,
        thirdPartyTunInterface: nil,
        missingProxyBypassCIDRs: [],
        syncedProxyBypassSummary: nil,
        suggestedTunExcludeCIDRs: []
    )
    @Published private(set) var isProbing: Bool = false

    private var timerCancellable: AnyCancellable?
    private var proxyObserver: SystemProxyChangeObserver?
    private var trackedGateways: Set<String> = []
    private var trackedProxyEndpoints: Set<String> = []
    private(set) var trackedBypassCIDRs: [String] = []
    private var pendingRefresh = false

    private init() {
        timerCancellable = Timer.publish(every: 30.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self else { return }
                Task { await self.refreshAll() }
            }

        // 实时监听 SCDynamicStore 系统代理变更（500ms 防抖），秒级感知 Clash Guard 重置并幂等补回绕过项
        let observer = SystemProxyChangeObserver(debounceInterval: 0.5) {
            Task { @MainActor in
                await RouteHealthInspector.shared.refreshAll()
            }
        }
        observer.start()
        proxyObserver = observer
    }

    /// 同步已激活规则的探活目标与统一绕过网段（静态路由 + 纯 CIDR 代理分流，严格排除含域名混合分流）
    func updateTrackedRules(_ rules: [RouteRule]) {
        trackedGateways = Set(
            rules.filter { $0.isActive && !$0.isProxyRule && $0.gatewayType == .ipAddress }
                .map(\.gateway)
                .filter { RouteValidator.isValidIPv4($0) }
        )
        trackedProxyEndpoints = Set(
            rules.filter { $0.isActive && $0.isProxyRule && $0.isSplitProxy && RouteValidator.isValidIPv4($0.gateway) && $0.proxyPort > 0 }
                .map(\.healthProbeKey)
        )

        var bypassCIDRs: [String] = []
        var seen = Set<String>()
        for rule in rules where rule.isActive {
            if !rule.isProxyRule {
                if let prefix = IPv4CIDRUtils.prefixLength(forMask: rule.subnetMask) {
                    let cidr = "\(rule.network)/\(prefix)"
                    if seen.insert(cidr).inserted { bypassCIDRs.append(cidr) }
                }
            } else if rule.isPureCIDRProxy {
                // 纯 IP/CIDR 定向分流走 utun88 且不挂 PAC，必须纳入 ExceptionsList 防止浏览器流量被 Clash 劫持
                for target in rule.proxyIPRouteTargets {
                    if let prefix = IPv4CIDRUtils.prefixLength(forMask: target.mask) {
                        let cidr = "\(target.network)/\(prefix)"
                        if seen.insert(cidr).inserted { bypassCIDRs.append(cidr) }
                    }
                }
            }
        }
        trackedBypassCIDRs = bypassCIDRs
        Task { await refreshAll() }
    }

    func health(for gateway: String) -> GatewayHealthState {
        gatewayHealth[gateway] ?? .unknown
    }

    func health(forKey key: String) -> GatewayHealthState {
        gatewayHealth[key] ?? .unknown
    }

    func refreshAll() async {
        if isProbing {
            pendingRefresh = true
            return
        }
        isProbing = true
        defer {
            isProbing = false
            if pendingRefresh {
                pendingRefresh = false
                Task { await refreshAll() }
            }
        }

        let icmpTargets = Array(trackedGateways)
        let tcpTargets = Array(trackedProxyEndpoints)
        let bypassCIDRs = trackedBypassCIDRs
        let services = NetworkServiceManager.shared.profiles.filter(\.isOnline).map(\.serviceName)

        let (coex, healthMap) = await Task.detached(priority: .utility) { () -> (CoexistenceInfo, [String: GatewayHealthState]) in
            let coexInfo = Self.detectCoexistence(onlineServices: services, activeBypassCIDRs: bypassCIDRs)
            let results = await withTaskGroup(of: (String, GatewayHealthState).self, returning: [String: GatewayHealthState].self) { group in
                for gw in icmpTargets {
                    group.addTask { (gw, Self.probeGateway(gw)) }
                }
                for key in tcpTargets {
                    group.addTask {
                        let parts = key.split(separator: ":", maxSplits: 1)
                        guard parts.count == 2, let port = Int(parts[1]) else {
                            return (key, .unreachable(reason: "代理端口格式无效"))
                        }
                        return (key, Self.probeTCPPort(host: String(parts[0]), port: port))
                    }
                }
                var map: [String: GatewayHealthState] = [:]
                for await (k, state) in group { map[k] = state }
                return map
            }
            return (coexInfo, results)
        }.value

        if coexistence != coex { coexistence = coex }
        if gatewayHealth != healthMap { gatewayHealth = healthMap }
    }

    nonisolated private static func detectCoexistence(
        onlineServices: [String],
        activeBypassCIDRs: [String]
    ) -> CoexistenceInfo {
        var foundProxy: String? = nil
        for svc in onlineServices {
            if let ep = ProxyBypassManager.activeThirdPartyManualProxy(service: svc, runner: SystemProxyExecutor.runNetworkSetup) {
                foundProxy = "\(ep.host):\(ep.port)"
                break
            }
        }
        let bypassSync = ProxyBypassManager.syncStaticRouteBypass(
            onlineServices: onlineServices,
            activeStaticCIDRs: activeBypassCIDRs,
            enabled: ProxyBypassManager.isStaticRouteAutoBypassEnabled,
            runner: SystemProxyExecutor.runNetworkSetup
        )

        let routes = SystemRouteReader.readRoutes()
        let foundTun = routes.first { entry in
            let iface = entry.networkInterface
            let isOtherUtun = iface.hasPrefix("utun") && !ProxyTunnelCoordinator.managedDeviceNames.contains(iface)
            let dest = normalizeIPv4Destination(entry.destination)
            return isOtherUtun && (dest == "0.0.0.0" || dest == "128.0.0.0" || dest.hasPrefix("198.18."))
        }?.networkInterface

        return CoexistenceInfo(
            thirdPartyProxyEndpoint: foundProxy,
            thirdPartyTunInterface: foundTun,
            missingProxyBypassCIDRs: bypassSync.missingTokens,
            syncedProxyBypassSummary: bypassSync.summaryText,
            suggestedTunExcludeCIDRs: foundTun != nil ? activeBypassCIDRs : []
        )
    }

    /// 轻量 ICMP 单包探测（800ms 超时），判断静态路由下一跳网关是否在线
    nonisolated private static func probeGateway(_ ip: String) -> GatewayHealthState {
        let start = CFAbsoluteTimeGetCurrent()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/sbin/ping")
        proc.arguments = ["-c", "1", "-W", "800", "-n", ip]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return .reachable(latencyMs: max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000)))
            }
            return .unreachable(reason: "下一跳网关 \(ip) 无 ICMP 响应（超时或已断连）")
        } catch {
            return .unreachable(reason: error.localizedDescription)
        }
    }

    /// 500ms 非阻塞 TCP connect 探活，判断代理分流上游端口（如 172.20.10.1:1082）是否存活
    nonisolated static func probeTCPPort(host: String, port: Int, timeoutMs: Int32 = 500) -> GatewayHealthState {
        guard port > 0 && port <= 65535 else { return .unreachable(reason: "代理端口无效") }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            return .unreachable(reason: "代理地址无效：\(host)")
        }

        let start = CFAbsoluteTimeGetCurrent()
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return .unreachable(reason: "无法创建探测套接字") }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc < 0 && errno != EINPROGRESS {
            return .unreachable(reason: "代理端口 \(host):\(port) 不可达")
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, timeoutMs) > 0, (pfd.revents & Int16(POLLOUT)) != 0 else {
            return .unreachable(reason: "代理端口 \(host):\(port) 连接超时")
        }
        var soErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len) == 0, soErr == 0 else {
            return .unreachable(reason: "代理端口 \(host):\(port) 拒绝连接")
        }
        return .reachable(latencyMs: max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000)))
    }
}
