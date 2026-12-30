//
//  ProxyBypassManager.swift
//  StaticRouteHelper
//
//  管理 macOS 系统代理 ExceptionsList (Proxy Bypass Domains) 与分流目标的子网/域名冲突暂存及无损还原。
//

import Foundation

@available(macOS 14, *)
enum ProxyBypassManager {
    private static let snapshotPrefix = "proxyBypassSnapshot."
    private static let managedProxyPrefix = "srh.managedManualProxy."
    private static let staticBypassAddedPrefix = "srh.staticRouteBypassAdded."
    private static let executorLock = NSLock()
    private static var privilegedBypassExecutor: (@Sendable (_ service: String, _ domains: [String]) -> Bool)?

    /// 注册特权助手兜底执行器（普通权限 networksetup 写入绕过列表失败时回落至 root Helper）
    static func setPrivilegedBypassExecutor(_ executor: (@Sendable (_ service: String, _ domains: [String]) -> Bool)?) {
        executorLock.lock(); privilegedBypassExecutor = executor; executorLock.unlock()
    }

    private static func applyBypassDomains(service: String, domains: [String], runner: ([String]) throws -> String) -> Bool {
        SystemProxyChangeObserver.markSelfWrite()
        let args = ["-setproxybypassdomains", service] + (domains.isEmpty ? ["Empty"] : domains)
        if (try? runner(args)) != nil { return true }
        executorLock.lock(); let fallback = privilegedBypassExecutor; executorLock.unlock()
        return fallback?(service, domains) ?? false
    }

    /// 用户可选开关：开启系统代理时，自动将已激活的纯 L3 静态路由网段追加至 macOS 系统代理绕过列表
    static let staticRouteAutoBypassDefaultsKey = "coexistence.autoBypassStaticRoutes"

    static var isStaticRouteAutoBypassEnabled: Bool {
        UserDefaults.standard.object(forKey: staticRouteAutoBypassDefaultsKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: staticRouteAutoBypassDefaultsKey)
    }

    struct StaticBypassSyncResult: Equatable, Sendable {
        let syncedServices: [String]
        let bypassedTokens: [String]
        let missingTokens: [String]

        var summaryText: String? {
            guard !syncedServices.isEmpty, !bypassedTokens.isEmpty else { return nil }
            let svcs = syncedServices.joined(separator: "、")
            let nets = bypassedTokens.joined(separator: ", ")
            return "\(svcs) 已绕过 \(nets)"
        }
    }

    /// 记录本应用写入的手动系统代理指纹，确保后续清理时绝不误关 Clash/VPN 等第三方代理
    static func recordManagedManualProxy(service: String, host: String, port: String, defaults: UserDefaults = .standard) {
        defaults.set("\(host):\(port)", forKey: managedProxyPrefix + service)
    }

    /// 读取指定网卡上当前生效的第三方（非本应用写入）手动代理，供 PAC 兜底与防误杀校验使用
    static func activeThirdPartyManualProxy(
        service: String, runner: ([String]) throws -> String,
        defaults: UserDefaults = .standard, preferNativeRead: Bool = true
    ) -> (host: String, port: String)? {
        let managed = defaults.string(forKey: managedProxyPrefix + service)
        if preferNativeRead, SystemNetworkConfigReader.serviceID(forServiceName: service) != nil {
            guard let ep = SystemNetworkConfigReader.enabledManualProxyEndpoint(forServiceName: service) else { return nil }
            return "\(ep.host):\(ep.port)" != managed ? ep : nil
        }
        for flag in ["-getwebproxy", "-getsecurewebproxy", "-getsocksfirewallproxy"] {
            if let ep = readEnabledProxyEndpoint(flag: flag, service: service, runner: runner),
               "\(ep.host):\(ep.port)" != managed { return ep }
        }
        return nil
    }

    /// 仅当手动系统代理明确由本应用写入时才关闭，严禁误关 Clash Verge Rev / Surge / VPN 等第三方代理
    static func turnOffManagedManualProxiesIfOwned(service: String, runner: ([String]) throws -> String, defaults: UserDefaults = .standard) {
        let managed = defaults.string(forKey: managedProxyPrefix + service)
        let pairs: [(read: String, state: String)] = [
            ("-getwebproxy", "-setwebproxystate"),
            ("-getsecurewebproxy", "-setsecurewebproxystate"),
            ("-getsocksfirewallproxy", "-setsocksfirewallproxystate")
        ]
        for pair in pairs {
            guard let ep = readEnabledProxyEndpoint(flag: pair.read, service: service, runner: runner) else { continue }
            if let managed, "\(ep.host):\(ep.port)" == managed {
                _ = try? runner([pair.state, service, "off"])
            }
        }
        defaults.removeObject(forKey: managedProxyPrefix + service)
    }

    /// 仅当 Auto Proxy (PAC) URL 属于本应用本地服务时才关闭，严禁误关第三方 PAC
    static func turnOffManagedAutoProxyIfOwned(service: String, serviceKey: String, runner: ([String]) throws -> String) {
        let info: (enabled: Bool, url: String)
        if let native = SystemNetworkConfigReader.autoProxyInfo(forServiceName: service) {
            info = native
        } else {
            guard let out = try? runner(["-getautoproxyurl", service]) else { return }
            var e = false; var u = ""
            for line in out.components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("Enabled:") { e = t.lowercased().contains("yes") }
                else if t.hasPrefix("URL:") { u = t.replacingOccurrences(of: "URL:", with: "").trimmingCharacters(in: .whitespaces) }
            }
            info = (e, u)
        }
        guard info.enabled, info.url.contains("127.0.0.1:"),
              info.url.contains("srh=1") || info.url.contains("/\(serviceKey).pac") else { return }
        _ = try? runner(["-setautoproxystate", service, "off"])
    }

    private static func readEnabledProxyEndpoint(flag: String, service: String, runner: ([String]) throws -> String) -> (host: String, port: String)? {
        guard let out = try? runner([flag, service]) else { return nil }
        var enabled = false; var server = ""; var port = ""
        for line in out.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Enabled:") { enabled = t.lowercased().contains("yes") }
            else if t.hasPrefix("Server:") { server = t.replacingOccurrences(of: "Server:", with: "").trimmingCharacters(in: .whitespaces) }
            else if t.hasPrefix("Port:") { port = t.replacingOccurrences(of: "Port:", with: "").trimmingCharacters(in: .whitespaces) }
        }
        guard enabled, !server.isEmpty, !port.isEmpty, port != "0" else { return nil }
        return (server, port)
    }

    /// 当分流目标命中系统 ExceptionsList（如默认 10.0.0.0/8、172.16.0.0/12、192.168.0.0/16）时，暂存快照并移除冲突项
    static func reconcileForSplitRules(
        service: String, ipTargets: [TunRouteTarget], rawTargetList: [String],
        runner: ([String]) throws -> String, defaults: UserDefaults = .standard, preferNativeRead: Bool = true
    ) {
        let snapshotKey = snapshotPrefix + service
        let baseline = defaults.stringArray(forKey: snapshotKey)
            ?? readCurrentBypassDomains(service: service, runner: runner, preferNativeRead: preferNativeRead)
        guard !baseline.isEmpty else { return }
        let rawDomains = rawTargetList
            .filter { !$0.contains("/") && !RouteValidator.isValidIPv4($0) }
            .map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "*.")) }
        let filtered = baseline.filter { !doesEntryConflict(entry: $0, ipTargets: ipTargets, domainTargets: rawDomains) }
        if filtered != baseline {
            if applyBypassDomains(service: service, domains: filtered, runner: runner),
               defaults.stringArray(forKey: snapshotKey) == nil {
                defaults.set(baseline, forKey: snapshotKey)
            }
        } else if defaults.stringArray(forKey: snapshotKey) != nil {
            restoreIfSnapshotted(service: service, runner: runner, defaults: defaults)
        }
    }

    /// 停用分流代理时无损还原系统原有的 ExceptionsList（写入失败时不清除快照，保留后续恢复能力）
    static func restoreIfSnapshotted(service: String, runner: ([String]) throws -> String, defaults: UserDefaults = .standard) {
        let snapshotKey = snapshotPrefix + service
        guard let saved = defaults.stringArray(forKey: snapshotKey),
              applyBypassDomains(service: service, domains: saved, runner: runner) else { return }
        defaults.removeObject(forKey: snapshotKey)
    }

    /// 应用退出撤场：还原暂存快照并仅移除非保留的本应用追加条目（保留仍留内核的静态路由绕过项，绝不误删系统/VPN原有项）
    static func cleanupAllManagedBypassOnQuit(
        onlineServices: [String], preservingCIDRs: [String] = [],
        runner: ([String]) throws -> String, defaults: UserDefaults = .standard
    ) {
        let preservedSet = Set(normalizedBypassTokens(from: preservingCIDRs))
        for service in onlineServices {
            restoreIfSnapshotted(service: service, runner: runner, defaults: defaults)
            let addedKey = staticBypassAddedPrefix + service
            guard let prevAdded = defaults.stringArray(forKey: addedKey), !prevAdded.isEmpty else { continue }
            let toRemove = Set(prevAdded).subtracting(preservedSet)
            guard !toRemove.isEmpty else { continue }
            let current = readCurrentBypassDomains(service: service, runner: runner)
            let restored = current.filter { !toRemove.contains($0) }
            if restored == current || applyBypassDomains(service: service, domains: restored, runner: runner) {
                let kept = prevAdded.filter { preservedSet.contains($0) }
                if kept.isEmpty { defaults.removeObject(forKey: addedKey) }
                else { defaults.set(kept, forKey: addedKey) }
            }
        }
    }

    private static func readCurrentBypassDomains(service: String, runner: ([String]) throws -> String, preferNativeRead: Bool = true) -> [String] {
        if preferNativeRead, let native = SystemNetworkConfigReader.proxyBypassDomains(forServiceName: service) { return native }
        guard let out = try? runner(["-getproxybypassdomains", service]) else { return [] }
        return out.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.localizedCaseInsensitiveContains("aren't any bypass domains") }
    }

    /// 仅操作 macOS 系统代理 ExceptionsList（绝不修改代理开关、端口或第三方配置文件）：
    /// 开启时将已激活的纯静态路由网段幂等追加到系统绕过列表；停用或关闭开关时仅无损移除本应用追加的条目。
    static func syncStaticRouteBypass(
        onlineServices: [String], activeStaticCIDRs: [String], enabled: Bool,
        runner: ([String]) throws -> String, defaults: UserDefaults = .standard, preferNativeRead: Bool = true
    ) -> StaticBypassSyncResult {
        let desiredTokens = normalizedBypassTokens(from: activeStaticCIDRs)
        var syncedServices: [String] = []; var bypassedSet = Set<String>(); var missingSet = Set<String>()

        for service in onlineServices {
            let addedKey = staticBypassAddedPrefix + service
            let prevAdded = defaults.stringArray(forKey: addedKey) ?? []
            let hasThirdPartyProxy = activeThirdPartyManualProxy(
                service: service, runner: runner, defaults: defaults, preferNativeRead: preferNativeRead
            ) != nil

            if !enabled || desiredTokens.isEmpty {
                if !prevAdded.isEmpty {
                    let current = readCurrentBypassDomains(service: service, runner: runner, preferNativeRead: preferNativeRead)
                    let prevSet = Set(prevAdded)
                    let restored = current.filter { !prevSet.contains($0) }
                    if restored == current || applyBypassDomains(service: service, domains: restored, runner: runner) {
                        defaults.removeObject(forKey: addedKey)
                    }
                }
                if !enabled && hasThirdPartyProxy && !desiredTokens.isEmpty {
                    let current = readCurrentBypassDomains(service: service, runner: runner, preferNativeRead: preferNativeRead)
                    desiredTokens.filter { !isTokenCovered($0, by: current) }.forEach { missingSet.insert($0) }
                }
                continue
            }

            guard hasThirdPartyProxy else { continue }
            let current = readCurrentBypassDomains(service: service, runner: runner, preferNativeRead: preferNativeRead)
            let desiredSet = Set(desiredTokens)
            let staleSet = Set(prevAdded.filter { !desiredSet.contains($0) })
            let base = current.filter { !staleSet.contains($0) }
            let toAdd = desiredTokens.filter { !isTokenCovered($0, by: base) }
            let nextList = base + toAdd
            let writeSucceeded = (nextList == current) ? true : applyBypassDomains(service: service, domains: nextList, runner: runner)

            if writeSucceeded {
                let keptAdded = prevAdded.filter { desiredSet.contains($0) && nextList.contains($0) }
                let updatedAdded = Array(NSOrderedSet(array: keptAdded + toAdd)) as? [String] ?? (keptAdded + toAdd)
                if updatedAdded.isEmpty { defaults.removeObject(forKey: addedKey) }
                else { defaults.set(updatedAdded, forKey: addedKey) }
                syncedServices.append(service)
                desiredTokens.forEach { bypassedSet.insert($0) }
            } else {
                toAdd.forEach { missingSet.insert($0) }
            }
        }

        return StaticBypassSyncResult(
            syncedServices: syncedServices,
            bypassedTokens: desiredTokens.filter { bypassedSet.contains($0) },
            missingTokens: desiredTokens.filter { missingSet.contains($0) }
        )
    }

    private static func normalizedBypassTokens(from cidrs: [String]) -> [String] {
        var result: [String] = []
        for raw in cidrs {
            guard let parsed = IPv4CIDRUtils.parseCIDR(raw) else { continue }
            let token = parsed.prefixLength == 32 ? parsed.network : "\(parsed.network)/\(parsed.prefixLength)"
            if !result.contains(token) { result.append(token) }
        }
        return result
    }

    /// 判断目标网段是否已被现有 ExceptionsList 中的条目精确匹配或被更宽泛 CIDR 覆盖
    private static func isTokenCovered(_ token: String, by entries: [String]) -> Bool {
        if entries.contains(token) { return true }
        let targetCIDR = token.contains("/") ? token : "\(token)/32"
        guard let target = IPv4CIDRUtils.parseCIDR(targetCIDR),
              let targetNet = IPv4CIDRUtils.parseIPv4(target.network) else { return false }

        for entry in entries {
            let trimmed = entry.trimmingCharacters(in: .whitespaces)
            let entryCIDR = trimmed.contains("/") ? trimmed : (RouteValidator.isValidIPv4(trimmed) ? "\(trimmed)/32" : "")
            guard !entryCIDR.isEmpty,
                  let existing = IPv4CIDRUtils.parseCIDR(entryCIDR),
                  existing.prefixLength <= target.prefixLength else { continue }
            if IPv4CIDRUtils.contains(ip: targetNet, network: existing.network, prefixLength: existing.prefixLength) {
                return true
            }
        }
        return false
    }

    private static func doesEntryConflict(entry: String, ipTargets: [TunRouteTarget], domainTargets: [String]) -> Bool {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2, let prefix = Int(parts[1]),
               let norm = IPv4CIDRUtils.normalizeNetwork(ip: parts[0], prefixLength: prefix) {
                return ipTargets.contains {
                    IPv4CIDRUtils.subnetsOverlap(ipA: norm.network, maskA: norm.mask, ipB: $0.network, maskB: $0.mask)
                }
            }
        } else if RouteValidator.isValidIPv4(trimmed) {
            return ipTargets.contains {
                IPv4CIDRUtils.subnetsOverlap(ipA: trimmed, maskA: "255.255.255.255", ipB: $0.network, maskB: $0.mask)
            }
        } else {
            let clean = trimmed.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "*."))
            guard !clean.isEmpty, clean != "local", clean != "<local>", clean != "localhost" else { return false }
            return domainTargets.contains { $0 == clean || $0.hasSuffix("." + clean) || clean.hasSuffix("." + $0) }
        }
        return false
    }
}
