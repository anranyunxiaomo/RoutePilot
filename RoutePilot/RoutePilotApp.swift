//
//  RoutePilotApp.swift
//  StaticRouteHelper
//

import AppKit
import SwiftData
import SwiftUI

/// 应用退出撤场协调代理：存在活跃代理分流时弹出确认，避免直接退出留下失效 PAC 或孤儿 tun2socks
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var routerService: RouterService?

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard #available(macOS 14, *) else { return .terminateNow }
        let context = RoutePilotApp.sharedModelContainer.mainContext
        let rules = (try? context.fetch(FetchDescriptor<RouteRule>())) ?? []
        let activeProxies = rules.filter { $0.isSplitProxy && $0.isActive }
        guard !activeProxies.isEmpty else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = "当前有 \(activeProxies.count) 条代理分流规则正在运行"
        alert.informativeText = "直接退出将停止本地分流隧道与 PAC（内核静态路由不受影响）。建议隐藏到菜单栏保持后台运行。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "隐藏到菜单栏（推荐）")
        alert.addButton(withTitle: "停止分流并退出")
        alert.addButton(withTitle: "取消")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSApp.hide(nil)
            return .terminateCancel
        case .alertSecondButtonReturn:
            let services = Set(activeProxies.map(\.proxyService).filter { !$0.isEmpty })
            let preservedStaticCIDRs = rules.filter { !$0.isProxyRule && $0.isActive }.map(\.cidrNotation)
            routerService?.performCleanShutdownIfNeeded(activeProxyServices: services, preservedStaticCIDRs: preservedStaticCIDRs)
            for rule in activeProxies { rule.isActive = false }
            context.saveOrLog(operation: "AppDelegate.cleanQuit")
            return .terminateNow
        default:
            return .terminateCancel
        }
    }
}

@main
struct RoutePilotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    // RouterService uses ObservableObject so @StateObject works across scenes
    @StateObject private var routerService = RouterService()

    // 编辑场景保存失败的用户可见提示
    @StateObject private var persistenceAlert = PersistenceAlertController()

    // 使用 @State + 状态防线管理 MenuBarExtra 可见性，杜绝 @AppStorage 直接绑定导致的 KVO 写回死循环
    @State private var isMenuBarInserted: Bool = UserDefaults.standard.object(forKey: "menubar.enabled") as? Bool ?? true

    var body: some Scene {
        WindowGroup("静态路由助手", id: "main") {
            AppRootView()
                .environmentObject(routerService)
                .environmentObject(persistenceAlert)
                .task { await onStartup() }
                .onReceive(NotificationCenter.default.publisher(for: .routeDidChange)) { note in
                    handleRouteChange(note)
                }
                .onReceive(NotificationCenter.default.publisher(for: .routeTableNeedsRecalibration)) { _ in
                    handleRouteTableRecalibration()
                }
                .onReceive(NotificationCenter.default.publisher(for: .menuBarVisibilityDidChange)) { note in
                    if let enabled = note.object as? Bool, isMenuBarInserted != enabled {
                        isMenuBarInserted = enabled
                    }
                }
        }
        .commands { MenuBarCommand() }

        MenuBarExtra(
            isInserted: Binding(
                get: { isMenuBarInserted },
                set: { next in
                    guard next != isMenuBarInserted else { return }
                    isMenuBarInserted = next
                    UserDefaults.standard.set(next, forKey: "menubar.enabled")
                }
            )
        ) {
            MenuBarControlView()
                .environmentObject(routerService)
                .modelContainer(Self.sharedModelContainer)
        } label: {
            MenuBarStatusLabel()
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(routerService)
        }
    }

    // MARK: - Startup

    private func onStartup() async {
        await startupCalibration14()
    }

    @available(macOS 14, *)
    private func startupCalibration14() async {
        appDelegate.routerService = routerService
        routerService.installPrivilegedBypassExecutor()
        let context = Self.sharedModelContainer.mainContext

        await routerService.refreshSystemRoutes()

        let descriptor = FetchDescriptor<RouteRule>()
        if let rules = try? context.fetch(descriptor) {
            // 下线全局代理平滑降级：自动停用历史无目标全局代理并释放残留手动系统代理
            var legacyServices: Set<String> = []
            for r in rules where r.isLegacyGlobalProxy && r.isActive {
                r.isActive = false
                if !r.proxyService.isEmpty { legacyServices.insert(r.proxyService) }
            }
            let droppedServices = RouteStateCalibrator.calibrate(rules: rules, systemRoutes: routerService.systemRoutes)
                .union(legacyServices)
            await routerService.reconcileProxyRuntime(allRules: rules, droppedServices: droppedServices)
            await routerService.autoRestoreRoutesIfNeeded(rules, reason: "startup")
            await RouteAutoProfileEngine.shared.evaluateAndApply(context: context, routerService: routerService, reason: "startup", force: true)
            RouteHealthInspector.shared.updateTrackedRules(rules)
            syncSplitDNSAvailability(for: rules)
            context.saveOrLog(operation: "startupCalibration")
        } else {
            AppLog.persistence.error("启动时读取规则失败，跳过校准。")
        }

        // 启动后立即把迁移/校准产生的写入 checkpoint 进主文件，并开始定期刷新
        StoreFlusher.shared.start(backend: SwiftDataBackend.shared)
        StoreFlusher.shared.flushNow()
    }

    @available(macOS 14, *)
    @MainActor
    private func syncSplitDNSAvailability(for rules: [RouteRule]) {
        let directStaticCIDRs = rules.filter { !$0.isProxyRule && $0.isActive }.map(\.cidrNotation)
        let httpOnlyTunCIDRs = rules
            .filter { $0.isSplitProxy && $0.isActive && !$0.proxyUsesSOCKS && $0.hasIPProxyTargets }
            .flatMap { $0.proxyTargetList.filter { IPv4CIDRUtils.parseCIDR($0) != nil } }
        SplitDNSManager.shared.reconcileForHTTPOnlyTunSubnets(
            httpOnlyTunCIDRs: httpOnlyTunCIDRs,
            directStaticCIDRs: directStaticCIDRs,
            routerService: routerService
        )
    }

    // MARK: - Route Change Notification Handler

    @MainActor
    private func handleRouteChange(_ notification: Notification) {
        guard #available(macOS 14, *) else { return }
        guard
            let destination = notification.userInfo?["destination"] as? String,
            let gateway = notification.userInfo?["gateway"] as? String,
            let isAdd = notification.userInfo?["isAdd"] as? Bool
        else { return }

        let context = Self.sharedModelContainer.mainContext
        let descriptor = FetchDescriptor<RouteRule>()
        guard let rules = try? context.fetch(descriptor) else { return }

        if !isAdd {
            // 方向 1：若为非用户手动停用的纯静态路由被外部（如 Clash TUN 重载）删除，优先触发纯 L3 路由主权守护自动补回
            if PureL3RouteGuard.shared.handleExternalRouteDeletion(
                destination: destination,
                gateway: gateway,
                rules: rules,
                routerService: routerService,
                context: context
            ) {
                return
            }
        } else {
            // 检测到第三方 TUN 写入新路由时，防抖巡检已激活静态路由是否完整
            PureL3RouteGuard.shared.handleThirdPartyTunRouteEvent(
                gateway: gateway,
                rules: rules,
                routerService: routerService,
                context: context
            )
        }

        var changed = false
        for rule in rules {
            guard rule.network == destination && rule.gateway == gateway else { continue }
            if rule.isActive != isAdd {
                rule.isActive = isAdd
                changed = true
            }
        }
        if changed { context.saveOrLog(operation: "handleRouteChange") }
    }

    /// 路由表可能失配（事件丢失 / 网络拔插）时的全量对账（issue #20）：
    /// 以当前系统路由表为准修正所有规则的 isActive 并落盘。
    @MainActor
    private func handleRouteTableRecalibration() {
        guard #available(macOS 14, *) else { return }
        let context = Self.sharedModelContainer.mainContext
        let descriptor = FetchDescriptor<RouteRule>()
        guard let rules = try? context.fetch(descriptor) else {
            AppLog.persistence.error("对账时读取规则失败")
            return
        }
        let droppedServices = RouteStateCalibrator.calibrate(rules: rules, systemRoutes: routerService.systemRoutes)
        context.saveOrLog(operation: "routeTableRecalibration")
        NetworkServiceManager.shared.refresh()
        Task { @MainActor in
            // 仅当检测到代理规则因拔线等原因失活时才触发代理运行时清理，设立状态防线杜绝 utun 事件回环
            if !droppedServices.isEmpty {
                await routerService.reconcileProxyRuntime(allRules: rules, droppedServices: droppedServices)
            }
            await routerService.autoRestoreRoutesIfNeeded(rules, reason: "recalibration")
            await RouteAutoProfileEngine.shared.evaluateAndApply(context: context, routerService: routerService, reason: "recalibration")
            RouteHealthInspector.shared.updateTrackedRules(rules)
            syncSplitDNSAvailability(for: rules)
            context.saveOrLog(operation: "autoRestoreAfterRecalibration")
        }
    }

    // MARK: - SwiftData Container

    /// 专属路径的 SwiftData 容器（迁移、恢复与 checkpoint 逻辑见 SwiftDataBackend）
    @available(macOS 14, *)
    static let sharedModelContainer: ModelContainer = SwiftDataBackend.shared.container
}

// MARK: - AppRootView

/// Root view that injects .modelContainer on macOS 14+, passes through on macOS 12–13.
struct AppRootView: View {
    var body: some View {
        if #available(macOS 14, *) {
            MainWindow()
                .modelContainer(RoutePilotApp.sharedModelContainer)
        } else {
            MainWindow()
        }
    }
}
