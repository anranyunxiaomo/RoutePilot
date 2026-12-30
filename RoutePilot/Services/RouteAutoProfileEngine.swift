//
//  RouteAutoProfileEngine.swift
//  StaticRouteHelper
//
//  场景化网络环境自动触发引擎：
//  采用「优先级赢家制（Priority-First）」+「代理端口 300ms TCP 就绪预检」+「去编号网卡漂移兜底」，
//  支持双场景（有线静态路由 / iPhone USB 代理分流）热插拔无缝切换且绝不后遍历反杀。
//

import Foundation
import SwiftData

@available(macOS 14, *)
@MainActor
final class RouteAutoProfileEngine {
    static let shared = RouteAutoProfileEngine()

    /// 状态防线：防止对账触发路由写入后引发的内核事件再次重入形成死循环
    private var isEvaluating = false
    private var lastEnvironmentSignature: String = ""

    private init() {}

    /// 评估所有配置了自动触发条件的分组，按优先级赢家制自动激活或停用
    func evaluateAndApply(
        context: ModelContext,
        routerService: RouterService,
        reason: String,
        force: Bool = false
    ) async {
        guard !isEvaluating else { return }
        guard routerService.helperStatus == .installed else { return }

        let groupDesc = FetchDescriptor<RouteGroup>(sortBy: [SortDescriptor(\.sortOrder)])
        let ruleDesc = FetchDescriptor<RouteRule>()
        guard let groups = try? context.fetch(groupDesc),
              let allRules = try? context.fetch(ruleDesc) else {
            return
        }

        let managedGroups = groups.filter(\.hasAutoTrigger)
        guard !managedGroups.isEmpty else { return }

        let onlineProfiles = NetworkServiceManager.shared.profiles.filter(\.isOnline)
        let signature = onlineProfiles
            .sorted { $0.serviceName < $1.serviceName }
            .map { "\($0.serviceName)=\($0.ipv4Address)/\($0.routerGateway)" }
            .joined(separator: "|")

        if !force && reason == "recalibration" && signature == lastEnvironmentSignature {
            return
        }

        isEvaluating = true
        defer {
            lastEnvironmentSignature = signature
            isEvaluating = false
        }

        // 1. 批量判定哪些分组命中在线网卡条件，并对含代理分流规则的候选分组执行 300ms 非阻塞 TCP 端口就绪预检
        var matchedGroupIDs = Set<UUID>()
        var readyGroups: [RouteGroup] = []
        for group in managedGroups {
            guard matchesCondition(group: group, onlineProfiles: onlineProfiles) else { continue }
            guard await isProxyReadinessSatisfied(for: group.routes) else {
                AppLog.persistence.info("[AutoProfile] 分组「\(group.name, privacy: .public)」上游代理端口未就绪，跳过切换")
                continue
            }
            matchedGroupIDs.insert(group.id)
            readyGroups.append(group)
        }

        var changed = false

        // 2. 优先级赢家制：若存在命中的独占分组，仅取 sortOrder 最小的唯一最高优先级赢家，防双在线时低优先级反杀
        if let winner = readyGroups.first(where: \.autoExclusiveActivate) {
            let keepIDs = Set(winner.routes.map(\.id))
            let others = allRules.filter { $0.isActive && !keepIDs.contains($0.id) }
            if !others.isEmpty {
                _ = await routerService.deactivateRoutes(others)
                changed = true
            }
            let inactive = winner.routes.filter { !$0.isActive && !$0.isLegacyGlobalProxy }
            if !inactive.isEmpty {
                AppLog.persistence.info("[AutoProfile] 命中最高优先级独占分组「\(winner.name, privacy: .public)」(\(reason, privacy: .public))，激活 \(inactive.count) 条规则")
                _ = await routerService.activateRoutes(inactive)
                changed = true
            }
        } else {
            // 非独占模式：先停用离线分组，再按优先级依次激活命中分组
            for group in managedGroups where !matchedGroupIDs.contains(group.id) && group.autoDeactivateOnDisconnect {
                let active = group.routes.filter(\.isActive)
                if !active.isEmpty {
                    AppLog.persistence.info("[AutoProfile] 离开场景分组「\(group.name, privacy: .public)」(\(reason, privacy: .public))，停用 \(active.count) 条规则")
                    _ = await routerService.deactivateRoutes(active)
                    changed = true
                }
            }
            for group in readyGroups {
                let inactive = group.routes.filter { !$0.isActive && !$0.isLegacyGlobalProxy }
                if !inactive.isEmpty {
                    AppLog.persistence.info("[AutoProfile] 命中场景分组「\(group.name, privacy: .public)」(\(reason, privacy: .public))，激活 \(inactive.count) 条规则")
                    _ = await routerService.activateRoutes(inactive)
                    changed = true
                }
            }
        }

        if changed {
            RouteHealthInspector.shared.updateTrackedRules(allRules)
            let directStaticCIDRs = allRules.filter { $0.isActive && !$0.isProxyRule }.map(\.cidrNotation)
            let httpOnlyTunCIDRs = allRules
                .filter { $0.isActive && $0.isPureCIDRProxy && !$0.proxyUsesSOCKS }
                .flatMap(\.proxyIPRouteTargets)
                .compactMap { t -> String? in
                    guard let p = IPv4CIDRUtils.prefixLength(forMask: t.mask) else { return nil }
                    return "\(t.network)/\(p)"
                }
            SplitDNSManager.shared.reconcileForHTTPOnlyTunSubnets(
                httpOnlyTunCIDRs: httpOnlyTunCIDRs,
                directStaticCIDRs: directStaticCIDRs,
                routerService: routerService
            )
            context.saveOrLog(operation: "RouteAutoProfileEngine.\(reason)")
        }
    }

    /// 判定分组网卡上线与可选网段前缀条件（支持精确匹配 + 去编号漂移兜底如 "iPhone USB" -> "iPhone USB 2"）
    private func matchesCondition(group: RouteGroup, onlineProfiles: [NetworkServiceProfile]) -> Bool {
        let targetSvc = group.autoTriggerService.trimmingCharacters(in: .whitespaces)
        guard !targetSvc.isEmpty else { return false }
        let prefix = group.autoTriggerSubnetPrefix.trimmingCharacters(in: .whitespaces)

        if let exact = onlineProfiles.first(where: { $0.serviceName == targetSvc }) {
            return matchesPrefix(profile: exact, prefix: prefix)
        }

        // 去编号后缀回退（如 "iPhone USB" 离线但 "iPhone USB 2" 在线）
        let targetBase = stripTrailingNumberSuffix(targetSvc)
        let candidates = onlineProfiles.filter { stripTrailingNumberSuffix($0.serviceName) == targetBase }
        guard !candidates.isEmpty else { return false }
        if !prefix.isEmpty {
            return candidates.contains { matchesPrefix(profile: $0, prefix: prefix) }
        }
        return candidates.count == 1
    }

    private func matchesPrefix(profile: NetworkServiceProfile, prefix: String) -> Bool {
        guard !prefix.isEmpty else { return true }
        return profile.ipv4Address.hasPrefix(prefix) || profile.routerGateway.hasPrefix(prefix)
    }

    /// 剥离 macOS 网卡漂移产生的尾部编号（如 "iPhone USB 2" -> "iPhone USB"）
    private func stripTrailingNumberSuffix(_ name: String) -> String {
        let parts = name.split(separator: " ")
        guard parts.count >= 2, let last = parts.last, Int(last) != nil else { return name }
        return parts.dropLast().joined(separator: " ")
    }

    /// 代理分流规则 300ms 非阻塞 TCP 端口就绪预检（避免手机仅充电未开代理端口时误切）
    private func isProxyReadinessSatisfied(for rules: [RouteRule]) async -> Bool {
        let proxyEndpoints: [(host: String, port: Int)] = rules
            .filter { $0.isProxyRule && $0.isSplitProxy && RouteValidator.isValidIPv4($0.gateway) && $0.proxyPort > 0 }
            .map { ($0.gateway, $0.proxyPort) }
        guard !proxyEndpoints.isEmpty else { return true }

        return await Task.detached(priority: .utility) {
            for ep in proxyEndpoints {
                if case .reachable = RouteHealthInspector.probeTCPPort(host: ep.host, port: ep.port, timeoutMs: 300) {
                    return true
                }
            }
            return false
        }.value
    }
}
