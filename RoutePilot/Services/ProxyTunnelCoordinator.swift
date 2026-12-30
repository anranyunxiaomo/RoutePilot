//
//  ProxyTunnelCoordinator.swift
//  StaticRouteHelper
//
//  负责透明代理实例编排：物理出口网卡解析、IP_BOUND_IF 级 SOCKS5 协议自动探测与多实例 utun 规格生成。
//

import Foundation
import Darwin

@available(macOS 14, *)
enum ProxyTunnelCoordinator {
    /// 透明代理专用虚拟网关网段前缀：198.19.240.2 ~ 198.19.247.2（对应 utun88 ~ utun95，避开 Clash/Mihomo 默认 198.18.0.0/16）
    static let maxInstances = 8
    static let baseDeviceUnit = 88
    static let baseThirdOctet = 240
    static let managedDeviceNames: Set<String> = Set((0..<maxInstances).map { "utun\(baseDeviceUnit + $0)" })

    /// 判断某个网关 IP 是否属于本应用托管的透明代理对端网关
    static func isManagedTunPeerGateway(_ gateway: String) -> Bool {
        for idx in 0..<maxInstances {
            if gateway == "198.19.\(baseThirdOctet + idx).2" {
                return true
            }
        }
        return false
    }

    private struct RuleSnapshot: Sendable {
        let host: String
        let port: Int
        let service: String
        let prefersSOCKS: Bool
        let fallbackURL: String
        let targets: [TunRouteTarget]
    }

    private struct UpstreamKey: Hashable, Sendable {
        let host: String
        let port: Int
        let outboundInterface: String
    }

    /// 根据当前激活的代理规则集，在后台完成网卡映射与协议探测，生成多实例 TunInstanceSpec 列表
    @MainActor
    static func buildInstanceSpecs(from activeProxyRules: [RouteRule]) async -> [TunInstanceSpec] {
        let snapshots: [RuleSnapshot] = activeProxyRules.filter(\.isSplitProxy).map { rule in
            RuleSnapshot(
                host: rule.gateway,
                port: rule.proxyPort,
                service: rule.proxyService,
                prefersSOCKS: rule.proxyUsesSOCKS,
                fallbackURL: rule.fallbackTunProxyURL,
                targets: rule.proxyIPRouteTargets.filter { !($0.network == "0.0.0.0" && $0.mask == "0.0.0.0") }
            )
        }

        guard !snapshots.isEmpty else { return [] }

        return await Task.detached(priority: .userInitiated) {
            let serviceMap = SystemProxyExecutor.hardwarePortDeviceMap()
            let onlineInterfaces = SystemRouteReader.interfaceNamesWithIPv4()

            var orderedKeys: [UpstreamKey] = []
            var groupedRoutes: [UpstreamKey: [TunRouteTarget]] = [:]
            var keyMeta: [UpstreamKey: (service: String, prefersSOCKS: Bool, fallbackURL: String)] = [:]

            for snap in snapshots where !snap.targets.isEmpty {
                let mappedIf = serviceMap[snap.service] ?? ""
                if !mappedIf.isEmpty && !onlineInterfaces.contains(mappedIf) {
                    continue
                }
                let key = UpstreamKey(host: snap.host, port: snap.port, outboundInterface: mappedIf)
                if groupedRoutes[key] == nil {
                    orderedKeys.append(key)
                    groupedRoutes[key] = []
                    keyMeta[key] = (snap.service, snap.prefersSOCKS, snap.fallbackURL)
                } else if snap.prefersSOCKS {
                    keyMeta[key]?.prefersSOCKS = true
                }

                var existing = Set(groupedRoutes[key] ?? [])
                for target in snap.targets where !existing.contains(target) {
                    existing.insert(target)
                    groupedRoutes[key]?.append(target)
                }
            }

            var specs: [TunInstanceSpec] = []
            for (idx, key) in orderedKeys.prefix(maxInstances).enumerated() {
                guard let routes = groupedRoutes[key], !routes.isEmpty,
                      let meta = keyMeta[key] else { continue }

                let socks5Supported = meta.prefersSOCKS
                    || probeSOCKS5Handshake(host: key.host, port: key.port, boundInterface: key.outboundInterface)

                // 直接由 tun2socks --interface <bsdIf> 在内核 Socket 层绑定物理出口网卡直连上游，零中继额外跳数
                let resolvedURL = socks5Supported ? "socks5://\(key.host):\(key.port)" : meta.fallbackURL
                let octet = baseThirdOctet + idx
                specs.append(TunInstanceSpec(
                    device: "utun\(baseDeviceUnit + idx)",
                    localIP: "198.19.\(octet).1",
                    peerIP: "198.19.\(octet).2",
                    proxyURL: resolvedURL,
                    outboundInterface: key.outboundInterface,
                    routes: routes
                ))
            }
            return specs
        }.value
    }

    /// 绑定指定物理出口网卡（IP_BOUND_IF），在 350ms 内完成非阻塞 SOCKS5 免密握手探测
    static func probeSOCKS5Handshake(host: String, port: Int, boundInterface: String, timeoutMs: Int32 = 350) -> Bool {
        guard port > 0 && port <= 65535 else { return false }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }

        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        if !boundInterface.isEmpty {
            var ifIdx = if_nametoindex(boundInterface)
            if ifIdx != 0 {
                _ = setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifIdx, socklen_t(MemoryLayout<UInt32>.size))
            }
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let connectRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectRes < 0 && errno != EINPROGRESS { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, timeoutMs) > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return false }

        var sockErr: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &errLen) == 0, sockErr == 0 else { return false }

        let greeting: [UInt8] = [0x05, 0x01, 0x00]
        guard Darwin.send(fd, greeting, greeting.count, 0) == greeting.count else { return false }

        pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&pfd, 1, timeoutMs) > 0, (pfd.revents & Int16(POLLIN)) != 0 else { return false }

        var resp = [UInt8](repeating: 0, count: 2)
        let n = Darwin.recv(fd, &resp, 2, 0)
        return n == 2 && resp[0] == 0x05 && resp[1] == 0x00
    }
}
