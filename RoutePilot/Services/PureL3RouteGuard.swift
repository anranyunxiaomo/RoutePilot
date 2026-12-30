//
//  PureL3RouteGuard.swift
//  StaticRouteHelper
//
//  方向 1 核心：纯内核 L3 路由主权守护。
//  监听外部 RTM_DELETE 或第三方 VPN/Clash TUN 路由重载事件，
//  在物理网卡仍在线且非用户手动停用时，150ms 内自动补回被冲掉的静态路由并触发半开连接清理，
//  确保静态路由 100% 保持纯内核零损耗直通，不被第三方 TUN 抢占。
//

import Darwin
import Foundation
import SwiftData

@available(macOS 14, *)
@MainActor
final class PureL3RouteGuard: ObservableObject {
    static let shared = PureL3RouteGuard()
    static let guardEnabledDefaultsKey = "coexistence.pureL3RouteGuardEnabled"

    @Published private(set) var lastGuardSummary: String?
    @Published private(set) var guardedRecoveryCount: Int = 0

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: guardEnabledDefaultsKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: guardEnabledDefaultsKey)
    }

    private var recentAttempts: [UUID: [Date]] = [:]
    private var tunSweepTask: Task<Void, Never>?

    private init() {}

    /// 当内核 PF_ROUTE 收到非用户触发的 RTM_DELETE 时，若对应物理网卡仍在线，自动守护补回纯 L3 静态路由
    func handleExternalRouteDeletion(
        destination: String,
        gateway: String,
        rules: [RouteRule],
        routerService: RouterService,
        context: ModelContext
    ) -> Bool {
        guard Self.isEnabled, routerService.helperStatus == .installed else { return false }

        let activeProxyCIDRs = activeProxyExactCIDRKeys(in: rules)
        let victims = rules.filter { rule in
            !rule.isProxyRule
                && rule.isActive
                && rule.network == destination
                && rule.gateway == gateway
                && !routerService.manuallyDeactivatedIDs.contains(rule.id)
                && rule.exactCIDRKeys.isDisjoint(with: activeProxyCIDRs)
        }
        guard !victims.isEmpty else { return false }

        let onlineInterfaces = SystemRouteReader.interfaceNamesWithIPv4()
        let serviceMap = SystemProxyExecutor.cachedHardwarePortDeviceMap()
        let recoverable = victims.filter { rule in
            guard canAttemptRecovery(for: rule.id) else { return false }
            return isPhysicalOutletOnline(rule: rule, onlineInterfaces: onlineInterfaces, serviceMap: serviceMap)
        }
        guard !recoverable.isEmpty else { return false }

        let recoverableIDs = recoverable.map(\.id)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self else { return }
            // 150ms 后按 UUID 从 context 重新拉取最新规则，避免操作已删除或过期的模型快照
            guard let freshRules = try? context.fetch(FetchDescriptor<RouteRule>()) else { return }
            let freshProxyCIDRs = self.activeProxyExactCIDRKeys(in: freshRules)
            let freshByID = Dictionary(uniqueKeysWithValues: freshRules.map { ($0.id, $0) })
            var recoveredCIDRs: [String] = []
            for id in recoverableIDs {
                guard let rule = freshByID[id],
                      !rule.isProxyRule,
                      rule.exactCIDRKeys.isDisjoint(with: freshProxyCIDRs),
                      !routerService.manuallyDeactivatedIDs.contains(rule.id) else { continue }
                self.recordAttempt(for: rule.id)
                do {
                    try await routerService.activateRoute(rule, allRules: freshRules)
                    rule.isActive = true
                    recoveredCIDRs.append(rule.network)
                } catch {
                    AppLog.persistence.info("[RouteGuard] 补回 \(rule.network, privacy: .public) 跳过：\(error.localizedDescription, privacy: .public)")
                    // 补回失败时异步校准真实内核状态，防止 isActive 永久停留在假激活态
                    routerService.reconcileActiveState(for: rule)
                }
            }
            if !recoveredCIDRs.isEmpty {
                context.saveOrLog(operation: "pureL3RouteGuardRecover")
                self.guardedRecoveryCount += recoveredCIDRs.count
                self.lastGuardSummary = "已守护补回 \(recoveredCIDRs.joined(separator: ", "))"
                RouteHealthInspector.shared.updateTrackedRules(freshRules)
            }
        }
        return true
    }

    /// 当检测到第三方 utun（如 Clash TUN 重载写入 198.18.0.0 网关路由）时，防抖巡检所有已激活静态路由
    func handleThirdPartyTunRouteEvent(
        gateway: String,
        rules: [RouteRule],
        routerService: RouterService,
        context: ModelContext
    ) {
        let isManagedSelfTun = ProxyTunnelCoordinator.managedDeviceNames.contains(gateway)
            || ProxyTunnelCoordinator.isManagedTunPeerGateway(gateway)
        guard Self.isEnabled,
              routerService.helperStatus == .installed,
              !isManagedSelfTun,
              gateway.hasPrefix("198.18.") || gateway.hasPrefix("utun") else {
            return
        }
        tunSweepTask?.cancel()
        tunSweepTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let self else { return }
            let freshRules = (try? context.fetch(FetchDescriptor<RouteRule>())) ?? rules
            await self.verifyAndRepairActiveStaticRoutes(rules: freshRules, routerService: routerService, context: context)
            await self.verifyActiveTunRoutes(rules: freshRules, routerService: routerService)
        }
    }

    /// 核查所有应处于激活态的纯静态路由是否完整存在于内核表，缺失则自动补回
    func verifyAndRepairActiveStaticRoutes(
        rules: [RouteRule],
        routerService: RouterService,
        context: ModelContext
    ) async {
        guard Self.isEnabled, routerService.helperStatus == .installed else { return }
        let sysRoutes = SystemRouteReader.readRoutes()
        let onlineInterfaces = SystemRouteReader.interfaceNamesWithIPv4()
        let serviceMap = SystemProxyExecutor.cachedHardwarePortDeviceMap()

        let activeProxyCIDRs = activeProxyExactCIDRKeys(in: rules)
        let missing = rules.filter { rule in
            guard !rule.isProxyRule,
                  rule.isActive,
                  rule.exactCIDRKeys.isDisjoint(with: activeProxyCIDRs),
                  !routerService.manuallyDeactivatedIDs.contains(rule.id),
                  canAttemptRecovery(for: rule.id),
                  isPhysicalOutletOnline(rule: rule, onlineInterfaces: onlineInterfaces, serviceMap: serviceMap) else {
                return false
            }
            let exists = sysRoutes.contains { entry in
                normalizeIPv4Destination(entry.destination) == rule.network && entry.gateway == rule.gateway
            }
            return !exists
        }
        guard !missing.isEmpty else { return }

        var repaired: [String] = []
        for rule in missing {
            recordAttempt(for: rule.id)
            do {
                try await routerService.activateRoute(rule, allRules: rules)
                repaired.append(rule.network)
            } catch {
                AppLog.persistence.info("[RouteGuard] TUN 重载补回失败：\(error.localizedDescription, privacy: .public)")
            }
        }
        if !repaired.isEmpty {
            context.saveOrLog(operation: "pureL3RouteGuardSweep")
            guardedRecoveryCount += repaired.count
            lastGuardSummary = "已抵御 TUN 覆盖并补回 \(repaired.joined(separator: ", "))"
        }
    }

    /// 第三方 TUN 重载时核查已激活纯 CIDR 透明分流规则的 utun 接口与路由完整性，缺失且网卡在线时自动幂等重建
    private func verifyActiveTunRoutes(rules: [RouteRule], routerService: RouterService) async {
        let activeProxies = rules.filter { $0.isPureCIDRProxy && $0.isActive }
        guard !activeProxies.isEmpty else { return }
        let sysRoutes = SystemRouteReader.readRoutes()
        let onlineInterfaces = SystemRouteReader.interfaceNamesWithIPv4()
        let serviceMap = SystemProxyExecutor.cachedHardwarePortDeviceMap()

        let needsRebuild = activeProxies.contains { rule in
            guard isPhysicalOutletOnline(rule: rule, onlineInterfaces: onlineInterfaces, serviceMap: serviceMap) else {
                return false
            }
            if if_nametoindex("utun\(ProxyTunnelCoordinator.baseDeviceUnit)") == 0 { return true }
            return rule.proxyIPRouteTargets.contains { target in
                let dest = normalizeIPv4Destination(target.network)
                return !sysRoutes.contains {
                    normalizeIPv4Destination($0.destination) == dest
                        && ProxyTunnelCoordinator.isManagedTunPeerGateway($0.gateway)
                }
            }
        }
        guard needsRebuild else { return }
        try? await routerService.syncTunTransparentProxy(activeProxyRules: rules.filter { $0.isSplitProxy && $0.isActive })
    }

    /// 收集当前所有已激活代理分流规则覆盖的精确 CIDR 键，防止 L3 守护误补已被代理通道接管的同网段路由
    private func activeProxyExactCIDRKeys(in rules: [RouteRule]) -> Set<String> {
        rules.filter { $0.isSplitProxy && $0.isActive }.reduce(into: Set<String>()) { acc, r in
            acc.formUnion(r.exactCIDRKeys)
        }
    }

    /// 防死循环限频：单条规则 5 秒内最多自动补回 2 次
    private func canAttemptRecovery(for id: UUID) -> Bool {
        let cutoff = Date().addingTimeInterval(-5.0)
        let recent = (recentAttempts[id] ?? []).filter { $0 > cutoff }
        recentAttempts[id] = recent
        return recent.count < 2
    }

    private func recordAttempt(for id: UUID) {
        var list = recentAttempts[id] ?? []
        list.append(Date())
        recentAttempts[id] = list
    }

    private func isPhysicalOutletOnline(
        rule: RouteRule,
        onlineInterfaces: Set<String>,
        serviceMap: [String: String]
    ) -> Bool {
        if rule.gatewayType == .interface {
            return onlineInterfaces.contains(rule.gateway)
        }
        if !rule.proxyService.isEmpty, let bsd = serviceMap[rule.proxyService], !bsd.isEmpty {
            return onlineInterfaces.contains(bsd)
        }
        return !onlineInterfaces.isEmpty
    }
}
