//
//  RouterService.swift
//  StaticRouteHelper
//

import Foundation
import Combine
import AppKit
import Network
import SecureXPC
import Blessed
import Authorized
import Darwin

// MARK: - Notification Names

extension Notification.Name {
    /// 当 PF_ROUTE 监听到路由变化（RTM_ADD / RTM_DELETE）时发布。
    /// userInfo keys: "destination" (String), "gateway" (String), "isAdd" (Bool)
    static let routeDidChange = Notification.Name("com.anran.routepilot.routeDidChange")
    /// 路由表可能与应用状态失配（事件丢失 / 网络变化），需要全量对账 isActive。
    static let routeTableNeedsRecalibration = Notification.Name("com.anran.routepilot.routeTableNeedsRecalibration")
}

// MARK: - SystemRouteEntry

/// 表示系统路由表中的一条条目（来自 PF_ROUTE socket）
struct SystemRouteEntry: Identifiable {
    let id = UUID()
    let destination: String
    let gateway: String
    let flags: String
    let networkInterface: String
    let expire: String
}

// MARK: - RouterError

/// RouterService 操作错误类型
enum RouterError: LocalizedError {
    /// Helper 未安装或不可达
    case helperNotAvailable
    /// PF_ROUTE socket 写入失败
    case routeWriteFailed(String)
    /// XPC 通信错误
    case xpcError(String)
    /// 自动重装流程正在进行
    case helperRecoveryInProgress
    /// 自动重装流程失败
    case helperRecoveryFailed(String)

    var errorDescription: String? {
        switch self {
        case .helperNotAvailable: return "Helper 工具未安装或不可用，请前往设置安装。"
        case .routeWriteFailed(let message): return "路由操作失败：\(message)"
        case .xpcError(let msg): return "XPC 通信错误：\(msg)"
        case .helperRecoveryInProgress: return "自动重装进行中，请稍候。"
        case .helperRecoveryFailed(let msg): return "自动重装失败：\(msg)"
        }
    }
}

struct SMAppServiceRecoveryState: Identifiable {
    let id = UUID()
    let errorMessage: String
    let canAutoReinstall: Bool
}

// MARK: - RouterService

/// 统一路由操作服务，封装 XPC 通信和 Helper 状态监控
/// Uses ObservableObject so it works as @EnvironmentObject on macOS 12+.
final class RouterService: ObservableObject {

    // MARK: Public State

    /// Helper 安装状态
    @Published var helperStatus: HelperToolInstallationState = .notInstalled
    /// 系统路由表缓存（来自 netstat -nr -f inet）
    @Published var systemRoutes: [SystemRouteEntry] = []
    /// 最近一次操作错误
    @Published var lastError: RouterError?
    /// SMAppService 发生 XPC 通信失败时的可恢复提示状态
    @Published var smAppServiceRecoveryState: SMAppServiceRecoveryState?
    /// 自动重装是否正在进行（用于并发保护和 UI 禁用）
    @Published var isAutoReinstallInProgress: Bool = false
    /// 启动或状态刷新时检测到 launchd 报 spawn failed / needs LWCR update（覆盖安装签名变化导致）
    @Published var helperNeedsLWCRRepair: Bool = false
    /// 同网段双通道自动互斥切换后的轻量 Toast 提示
    @Published var lastSwitchNotice: String?

    // MARK: Internal

    /// The privilege manager — exposed for UI access to activeMethod, isOptimizedMode, etc.
    let helperManager: PrivilegedHelperManager

    // MARK: Private

    let jobBlessXPCClient: XPCClient
    let appServiceXPCClient: XPCClient
    let helperMonitor: HelperToolMonitor
    let sharedConstants: SharedConstant

    /// 后台 PF_ROUTE 监听任务
    var monitoringTask: Task<Void, Never>?
    /// 网络路径监听（拔插网线 / 切换 Wi-Fi 时触发对账）
    var networkPathMonitor: NWPathMonitor?
    /// 网络变化对账的防抖任务
    var recalibrationDebounceTask: Task<Void, Never>?

    /// Combine subscriptions for helperManager state propagation.
    var helperManagerCancellables = Set<AnyCancellable>()
    /// Fallback polling when helper monitor cannot create filesystem watchers.
    var helperStatusFallbackPollingCancellable: AnyCancellable?
    var appDidBecomeActiveCancellable: AnyCancellable?
    var wakeNotificationCancellable: AnyCancellable?
    let helperStatusFallbackInterval: TimeInterval = 10
    var isHelperStatusFallbackEnabled = false
    var isAutoRestoring = false
    var lastAutoRestoreAt: Date = .distantPast
    @MainActor var manuallyDeactivatedIDs: Set<UUID> = []
    @MainActor var lastKnownOnlineInterfaces: Set<String> = []
    @MainActor var autoRestoreRetryTask: Task<Void, Never>?

    // MARK: Init

    init() {
        do {
            sharedConstants = try SharedConstant()
        } catch {
            fatalError("SharedConstant 初始化失败，请检查 PropertyListModifier.swift 脚本：\(error)")
        }
        jobBlessXPCClient = XPCClient.forMachService(named: sharedConstants.jobBlessMachServiceName)
        appServiceXPCClient = XPCClient.forMachService(named: sharedConstants.appServiceMachServiceName)
        helperMonitor = HelperToolMonitor(constants: sharedConstants)
        helperManager = PrivilegedHelperManager(constants: sharedConstants)

        // Derive initial helperStatus from manager state
        helperStatus = Self.resolveInstallationState(activeMethod: helperManager.activeMethod, isPendingApproval: helperManager.isPendingApproval, constants: sharedConstants)
        // Watch helper directories; on change, refresh manager state and re-derive helperStatus
        if helperMonitor.start(changeOccurred: { [weak self] _ in self?.refreshHelperStatusFromManager() }).isDegraded {
            enableHelperStatusFallbackPolling()
        }
        observeAppActivationForHelperStatusRefresh()

        // Propagate helperManager state changes (from didBecomeActive / Timer monitoring)
        // to helperStatus so the UI reflects switch state changes in real time.
        helperManager.$activeMethod
            .combineLatest(helperManager.$isPendingApproval)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (activeMethod, isPendingApproval) in
                guard let self else { return }
                let nextState = Self.resolveInstallationState(
                    activeMethod: activeMethod,
                    isPendingApproval: isPendingApproval,
                    constants: self.sharedConstants
                )
                if self.helperStatus != nextState {
                    self.helperStatus = nextState
                }
            }
            .store(in: &helperManagerCancellables)

        // 启动 PF_ROUTE 实时监听
        startRouteMonitor()
        // 网络变化（拔插网线 / 切换接口）时主动对账（issue #20）
        startNetworkPathMonitor()
        // 休眠唤醒后 1.5s 防抖全量对账，防止 utun88 或静态路由假活
        wakeNotificationCancellable = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.postRecalibrationDebounced(reason: "systemWake", interval: 1_500_000_000)
                }
            }
    }

    deinit {
        helperMonitor.stop(); helperStatusFallbackPollingCancellable?.cancel()
        appDidBecomeActiveCancellable?.cancel(); wakeNotificationCancellable?.cancel()
        monitoringTask?.cancel(); networkPathMonitor?.cancel(); recalibrationDebounceTask?.cancel()
    }

    /// 操作失败后将单条规则的 isActive 异步校准到真实状态（绝不在主线程同步读取系统路由表）。
    @available(macOS 14, *)
    @MainActor
    func reconcileActiveState(for rule: RouteRule) {
        Task {
            let routes = await Task.detached(priority: .userInitiated) { SystemRouteReader.readRoutes() }.value
            await MainActor.run {
                RouteStateCalibrator.calibrate(rules: [rule], systemRoutes: routes)
            }
        }
    }

    // MARK: - Route Operations (SwiftData path – macOS 14+)

    /// 激活规则（静态路由写内核路由表；定向代理分流走 utun / PAC；同网段自动互斥切换）
    @available(macOS 14, *)
    func activateRoute(_ rule: RouteRule, allRules: [RouteRule] = []) async throws {
        let precheck = await MainActor.run { () -> (isLegacyGlobal: Bool, conflicts: [RouteRule], notice: String?) in
            guard !rule.isLegacyGlobalProxy else { return (true, [], nil) }
            let targetKeys = rule.exactCIDRKeys
            guard !targetKeys.isEmpty else { return (false, [], nil) }
            let hits = allRules.filter { other in
                other.id != rule.id && other.isActive && !other.exactCIDRKeys.isDisjoint(with: targetKeys)
            }
            for c in hits { manuallyDeactivatedIDs.insert(c.id) }
            let notice: String? = hits.first.map { prev in
                let cidr = targetKeys.intersection(prev.exactCIDRKeys).sorted().first
                    ?? targetKeys.sorted().first ?? rule.cidrNotation
                let fromCh = prev.isProxyRule ? "跳板分流" : "物理直连"
                let toCh = rule.isProxyRule ? "跳板分流" : "物理直连"
                return "已切换 \(cidr)：\(fromCh) → \(toCh)"
            }
            return (false, hits, notice)
        }
        if precheck.isLegacyGlobal {
            throw RouterError.routeWriteFailed("旧版全局代理已下线，请编辑补充定向目标网段或域名")
        }
        for conflict in precheck.conflicts {
            try? await deactivateRoute(conflict, allRules: allRules)
        }

        let meta = await MainActor.run { () -> (isProxy: Bool, service: String, request: RouteWriteRequest, svcSnaps: [ProxyRuleSnapshot], allProxy: [RouteRule]) in
            _ = manuallyDeactivatedIDs.remove(rule.id)
            let req = RouteWriteRequest(
                network: rule.network,
                mask: rule.subnetMask,
                gateway: rule.gateway,
                gatewayType: rule.gatewayType == .ipAddress ? .ipAddress : .interface,
                add: true
            )
            guard rule.isProxyRule else { return (false, "", req, [], []) }
            var list = allRules.filter { $0.isSplitProxy && $0.proxyService == rule.proxyService && ($0.isActive || $0.id == rule.id) }
            if !list.contains(where: { $0.id == rule.id }) { list.append(rule) }
            var allActive = allRules.filter { $0.isSplitProxy && ($0.isActive || $0.id == rule.id) }
            if !allActive.contains(where: { $0.id == rule.id }) { allActive.append(rule) }
            return (true, rule.proxyService, req, list.map(ProxyRuleSnapshot.init), allActive)
        }
        if meta.isProxy {
            do {
                try await SystemProxyExecutor.syncProxyStateAsync(for: meta.service, activeSnapshots: meta.svcSnaps)
            } catch {
                throw RouterError.routeWriteFailed(error.localizedDescription)
            }
            try await syncTunTransparentProxy(activeProxyRules: meta.allProxy)
            await MainActor.run {
                rule.isActive = true
                if let notice = precheck.notice { lastSwitchNotice = notice }
            }
            return
        }

        guard helperStatus == .installed else { throw RouterError.helperNotAvailable }
        try await sendCommand(meta.request)
        await MainActor.run {
            rule.isActive = true
            if let notice = precheck.notice { lastSwitchNotice = notice }
        }
    }

    /// 停用规则（静态路由从内核路由表删除；定向代理同步关闭或更新该服务 PAC / utun）
    @available(macOS 14, *)
    func deactivateRoute(_ rule: RouteRule, allRules: [RouteRule] = []) async throws {
        let meta = await MainActor.run { () -> (isProxy: Bool, service: String, request: RouteWriteRequest, svcSnaps: [ProxyRuleSnapshot], allProxy: [RouteRule]) in
            _ = manuallyDeactivatedIDs.insert(rule.id)
            let req = RouteWriteRequest(
                network: rule.network,
                mask: rule.subnetMask,
                gateway: rule.gateway,
                gatewayType: rule.gatewayType == .ipAddress ? .ipAddress : .interface,
                add: false
            )
            guard rule.isProxyRule else { return (false, "", req, [], []) }
            let svcList = allRules.filter { $0.isSplitProxy && $0.proxyService == rule.proxyService && $0.isActive && $0.id != rule.id }
            let allList = allRules.filter { $0.isSplitProxy && $0.isActive && $0.id != rule.id }
            return (true, rule.proxyService, req, svcList.map(ProxyRuleSnapshot.init), allList)
        }
        if meta.isProxy {
            do {
                try await SystemProxyExecutor.syncProxyStateAsync(for: meta.service, activeSnapshots: meta.svcSnaps)
            } catch {
                throw RouterError.routeWriteFailed(error.localizedDescription)
            }
            try await syncTunTransparentProxy(activeProxyRules: meta.allProxy)
            await MainActor.run { rule.isActive = false }
            return
        }

        guard helperStatus == .installed else { throw RouterError.helperNotAvailable }
        try await sendCommand(meta.request)
        await MainActor.run { rule.isActive = false }
    }

}
