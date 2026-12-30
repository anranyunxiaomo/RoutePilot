//
//  SplitDNSManager.swift
//  StaticRouteHelper
//
//  管理企业内网 Split DNS 条目持久化、Privileged Helper 同步以及第三方 VPN/Clash 共存状态探测。
//

import Foundation
import SecureXPC

@available(macOS 14, *)
@MainActor
final class SplitDNSManager: ObservableObject {
    static let shared = SplitDNSManager()

    private static let storageKey = "srh.splitDNS.entries.v1"

    @Published private(set) var entries: [SplitDNSResolverEntry] = []
    @Published private(set) var isSyncing: Bool = false
    @Published private(set) var lastSyncError: String? = nil

    private var lastEffectiveSignature: String?

    var activeCount: Int { entries.filter(\.enabled).count }

    private init() { load() }

    /// 精准防黑洞对账：默认始终保留用户启用的全部 Split DNS（绝不误删公司 Wi-Fi 直连内网 DNS）；
    /// 仅当某条 Split DNS 的全部 nameserver 均落入纯 HTTP（非 SOCKS5）utun 分流段且无直连静态路由覆盖时，临时过滤该条。
    func reconcileForHTTPOnlyTunSubnets(
        httpOnlyTunCIDRs: [String],
        directStaticCIDRs: [String],
        routerService: RouterService
    ) {
        guard routerService.helperStatus == .installed else { return }
        let enabledEntries = entries.filter(\.enabled)
        guard !enabledEntries.isEmpty else {
            lastEffectiveSignature = ""
            return
        }

        let httpSubnets = httpOnlyTunCIDRs.compactMap(IPv4CIDRUtils.parseCIDR)
        let directSubnets = directStaticCIDRs.compactMap(IPv4CIDRUtils.parseCIDR)

        let effective = entries.map { entry -> SplitDNSResolverEntry in
            guard entry.enabled, !httpSubnets.isEmpty else { return entry }
            let serverIPs = entry.nameservers.compactMap(IPv4CIDRUtils.parseIPv4)
            guard !serverIPs.isEmpty else { return entry }
            let anyCoveredByDirect = serverIPs.contains { ip in
                directSubnets.contains { IPv4CIDRUtils.contains(ip: ip, network: $0.network, prefixLength: $0.prefixLength) }
            }
            let allBlockedByHTTPOnly = serverIPs.allSatisfy { ip in
                httpSubnets.contains { IPv4CIDRUtils.contains(ip: ip, network: $0.network, prefixLength: $0.prefixLength) }
            }
            guard !anyCoveredByDirect && allBlockedByHTTPOnly else { return entry }
            var copy = entry
            copy.enabled = false
            return copy
        }

        let sig = effective.filter(\.enabled)
            .map { "\($0.domain)=\($0.nameservers.joined(separator: ","))" }
            .sorted()
            .joined(separator: ";")
        guard sig != lastEffectiveSignature else { return }
        lastEffectiveSignature = sig

        Task {
            _ = try? await routerService.syncSplitDNS(entries: effective)
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([SplitDNSResolverEntry].self, from: data) else {
            return
        }
        entries = decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    /// 新增或更新同域名条目并立即同步至 /etc/resolver/
    func upsert(domain rawDomain: String, nameservers rawServers: String, note: String, routerService: RouterService) async {
        let cleanDomain = normalizeDomain(rawDomain)
        let servers = parseIPv4List(rawServers)
        guard !cleanDomain.isEmpty, !servers.isEmpty else {
            lastSyncError = "请输入合法的域名后缀（如 corp.internal）与至少一个 IPv4 DNS 地址。"
            return
        }
        if let idx = entries.firstIndex(where: { $0.domain == cleanDomain }) {
            entries[idx].nameservers = servers
            entries[idx].note = note.trimmingCharacters(in: .whitespaces)
            entries[idx].enabled = true
        } else {
            entries.append(SplitDNSResolverEntry(domain: cleanDomain, nameservers: servers, enabled: true, note: note.trimmingCharacters(in: .whitespaces)))
        }
        persist()
        await syncToSystem(using: routerService)
    }

    func toggle(id: UUID, routerService: RouterService) async {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].enabled.toggle()
        persist()
        await syncToSystem(using: routerService)
    }

    func remove(id: UUID, routerService: RouterService) async {
        entries.removeAll { $0.id == id }
        persist()
        await syncToSystem(using: routerService)
    }

    func syncToSystem(using routerService: RouterService) async {
        isSyncing = true
        lastSyncError = nil
        defer { isSyncing = false }
        do {
            let reply = try await routerService.syncSplitDNS(entries: entries)
            if reply.success {
                lastEffectiveSignature = entries.filter(\.enabled)
                    .map { "\($0.domain)=\($0.nameservers.joined(separator: ","))" }
                    .sorted()
                    .joined(separator: ";")
            } else {
                lastSyncError = reply.errorMessage ?? "同步 /etc/resolver 失败"
            }
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    func normalizeDomain(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while s.hasPrefix("*.") { s.removeFirst(2) }
        while s.hasPrefix(".") { s.removeFirst() }
        while s.hasSuffix(".") { s.removeLast() }
        return s
    }

    func parseIPv4List(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { RouteValidator.isValidIPv4($0) }
    }
}

extension RouterService {
    /// 通过 Privileged Helper 原子同步 /etc/resolver/<domain> 分域 DNS 文件
    func syncSplitDNS(entries: [SplitDNSResolverEntry]) async throws -> SplitDNSSyncReply {
        let client: XPCClient
        switch helperManager.activeMethod {
        case .smJobBless: client = jobBlessXPCClient
        case .smAppService: client = appServiceXPCClient
        case nil: throw RouterError.helperNotAvailable
        }
        return try await withCheckedThrowingContinuation { cont in
            client.sendMessage(SplitDNSSyncRequest(entries: entries), to: SharedConstant.splitDNSRoute) { res in
                switch res {
                case .success(let reply): cont.resume(returning: reply)
                case .failure(let err): cont.resume(throwing: RouterError.xpcError(err.localizedDescription))
                }
            }
        }
    }
}
