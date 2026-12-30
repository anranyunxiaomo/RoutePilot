//
//  NetworkServiceInspector.swift
//  StaticRouteHelper
//
//  探测本机 macOS 网络服务（网卡业务）的 BSD 接口、本机 IPv4、默认网关，并管理用户自定义网卡业务名称。
//

import Foundation
import Combine
import Darwin

struct NetworkServiceProfile: Identifiable, Equatable {
    var id: String { serviceName }
    /// 系统网络服务原名，如 "iPhone USB"、"Wi-Fi"、"USB 10/100/1000 LAN"
    let serviceName: String
    /// 底层 BSD 接口名，如 "en8"、"en0"
    let bsdDevice: String
    /// 当前分配的本机 IPv4 地址（未连接则为空）
    let ipv4Address: String
    /// 自动识别的该网卡下一跳网关 IP（如 "172.20.10.1"）
    let routerGateway: String
    /// 用户自定义业务备注名，如 "手机专网"、"办公内网"
    var customAlias: String
    /// 是否为当前系统默认路由（公网主出口）网卡
    var isPrimaryDefault: Bool = false

    var isOnline: Bool {
        !ipv4Address.isEmpty
    }

    /// 优先展示自定义业务名，如 "手机专网"（无备注时返回 "iPhone USB"）
    var primaryTitle: String {
        let trimmed = customAlias.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? serviceName : trimmed
    }

    /// 完整可读标签，如 "手机专网 (en8)" 或 "iPhone USB (en8)"
    var titleWithDevice: String {
        bsdDevice.isEmpty ? primaryTitle : "\(primaryTitle) (\(bsdDevice))"
    }

    /// 下拉列表详细描述，如 "手机专网 · iPhone USB (en8 · 网关 172.20.10.1)"
    var pickerDescription: String {
        let base = customAlias.isEmpty ? serviceName : "\(customAlias) (\(serviceName))"
        var meta: [String] = []
        if !bsdDevice.isEmpty { meta.append(bsdDevice) }
        if !routerGateway.isEmpty {
            meta.append("网关 \(routerGateway)")
        } else if !ipv4Address.isEmpty {
            meta.append(ipv4Address)
        } else {
            meta.append("未连接")
        }
        return "\(base) · \(meta.joined(separator: " · "))"
    }
}

@available(macOS 14, *)
@MainActor
final class NetworkServiceManager: ObservableObject {
    static let shared = NetworkServiceManager()

    private static let aliasesDefaultsKey = "networkService.customAliases"

    @Published private(set) var profiles: [NetworkServiceProfile] = []
    @Published private(set) var aliases: [String: String] = [:]

    private var recalibrationCancellable: AnyCancellable?

    private init() {
        if let saved = UserDefaults.standard.dictionary(forKey: Self.aliasesDefaultsKey) as? [String: String] {
            aliases = saved
        }
        refresh()

        recalibrationCancellable = NotificationCenter.default
            .publisher(for: .routeTableNeedsRecalibration)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refresh()
            }
    }

    /// 设置或清空指定系统网络服务的自定义业务名称（如将 "iPhone USB" 命名为 "手机专网"）
    func setAlias(_ rawAlias: String, for serviceName: String) {
        let trimmed = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            aliases.removeValue(forKey: serviceName)
        } else {
            aliases[serviceName] = trimmed
        }
        UserDefaults.standard.set(aliases, forKey: Self.aliasesDefaultsKey)
        profiles = profiles.map { item in
            guard item.serviceName == serviceName else { return item }
            var updated = item
            updated.customAlias = trimmed
            return updated
        }
    }

    /// 根据服务名或 BSD 设备名查询友好的业务标签
    func displayLabel(forService serviceName: String, bsdDeviceFallback: String = "") -> String {
        if !serviceName.isEmpty {
            if let hit = profiles.first(where: { $0.serviceName == serviceName }) {
                return hit.titleWithDevice
            }
            if let alias = aliases[serviceName], !alias.isEmpty {
                return "\(alias) (\(serviceName))"
            }
            return serviceName
        }
        if !bsdDeviceFallback.isEmpty {
            if let hit = profiles.first(where: { $0.bsdDevice == bsdDeviceFallback }) {
                return hit.titleWithDevice
            }
            return bsdDeviceFallback
        }
        return ""
    }

    /// 根据 BSD 接口名反查自定义业务名（供系统路由表展示如 "en8 · 手机专网"）
    func shortAlias(forBSDDevice device: String) -> String? {
        guard !device.isEmpty,
              let hit = profiles.first(where: { $0.bsdDevice == device }) else {
            return nil
        }
        return hit.primaryTitle
    }

    /// 异步采集本机所有网络服务、IPv4 地址及默认网关
    func refresh() {
        let currentAliases = aliases
        Task.detached(priority: .utility) {
            let computed = Self.collectProfiles(aliases: currentAliases)
            await MainActor.run {
                if self.profiles != computed {
                    self.profiles = computed
                }
            }
        }
    }

    nonisolated private static func collectProfiles(aliases: [String: String]) -> [NetworkServiceProfile] {
        let services = SystemProxyExecutor.listNetworkServices()
        let deviceMap = SystemProxyExecutor.hardwarePortDeviceMap()
        let ipv4ByIf = readInterfaceIPv4Addresses()
        let routes = SystemRouteReader.readRoutes()

        // 先从内核路由表的 default 条目提取各接口对应的真实网关，首条非 utun 物理口即默认主出口
        var gatewayByIf: [String: String] = [:]
        var primaryDefaultIf: String = ""
        for entry in routes {
            let normDest = normalizeIPv4Destination(entry.destination)
            guard normDest == "0.0.0.0" || entry.destination == "default" else { continue }
            if !entry.networkInterface.isEmpty {
                if RouteValidator.isValidIPv4(entry.gateway), gatewayByIf[entry.networkInterface] == nil {
                    gatewayByIf[entry.networkInterface] = entry.gateway
                }
                if primaryDefaultIf.isEmpty && !entry.networkInterface.hasPrefix("utun") && !entry.networkInterface.hasPrefix("lo") {
                    primaryDefaultIf = entry.networkInterface
                }
            }
        }

        // 若内核 default 被 VPN TUN 接管，则按 macOS 系统服务优先级顺序取首个在线（优先带网关）的硬件网卡作为主出口
        var routerCache: [String: String] = [:]
        func resolveRouter(for svc: String, bsd: String) -> String {
            if !bsd.isEmpty, let gw = gatewayByIf[bsd], !gw.isEmpty { return gw }
            if let cached = routerCache[svc] { return cached }
            let native = SystemNetworkConfigReader.routerGateway(forServiceName: svc) ?? ""
            let resolved = RouteValidator.isValidIPv4(native) ? native : readRouterFromNetworkSetup(service: svc)
            routerCache[svc] = resolved
            return resolved
        }

        var resolvedPrimaryService: String = ""
        if !primaryDefaultIf.isEmpty {
            resolvedPrimaryService = services.first { (deviceMap[$0] ?? "") == primaryDefaultIf } ?? ""
        }
        if resolvedPrimaryService.isEmpty {
            resolvedPrimaryService = services.first { svc in
                let bsd = deviceMap[svc] ?? ""
                guard !bsd.isEmpty, let ip = ipv4ByIf[bsd], !ip.isEmpty else { return false }
                return !resolveRouter(for: svc, bsd: bsd).isEmpty
            } ?? services.first { svc in
                let bsd = deviceMap[svc] ?? ""
                return !bsd.isEmpty && !(ipv4ByIf[bsd] ?? "").isEmpty
            } ?? ""
        }

        var list: [NetworkServiceProfile] = []
        for svc in services {
            let bsd = deviceMap[svc] ?? ""
            let ip = bsd.isEmpty ? "" : (ipv4ByIf[bsd] ?? "")
            let gw = ip.isEmpty ? "" : resolveRouter(for: svc, bsd: bsd)
            list.append(NetworkServiceProfile(
                serviceName: svc,
                bsdDevice: bsd,
                ipv4Address: ip,
                routerGateway: gw,
                customAlias: aliases[svc] ?? "",
                isPrimaryDefault: !resolvedPrimaryService.isEmpty && svc == resolvedPrimaryService
            ))
        }

        // 在线网卡优先排列，保持界面一眼聚焦当前活跃链路
        return list.sorted { lhs, rhs in
            if lhs.isOnline != rhs.isOnline {
                return lhs.isOnline && !rhs.isOnline
            }
            return false
        }
    }

    nonisolated private static func readInterfaceIPv4Addresses() -> [String: String] {
        var map: [String: String] = [:]
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return map }
        defer { freeifaddrs(first) }

        var cursor = first
        while true {
            let ifa = cursor.pointee
            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let flags = Int32(ifa.ifa_flags)
                if flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 {
                    let name = String(cString: ifa.ifa_name)
                    let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    var inAddr = sin.sin_addr
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &inAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        map[name] = String(cString: buf)
                    }
                }
            }
            guard let next = ifa.ifa_next else { break }
            cursor = next
        }
        return map
    }

    nonisolated private static func readRouterFromNetworkSetup(service: String) -> String {
        guard let out = try? SystemProxyExecutor.runNetworkSetup(["-getinfo", service]) else { return "" }
        for line in out.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Router:") {
                let val = trimmed.replacingOccurrences(of: "Router:", with: "").trimmingCharacters(in: .whitespaces)
                if RouteValidator.isValidIPv4(val) {
                    return val
                }
            }
        }
        return ""
    }
}
