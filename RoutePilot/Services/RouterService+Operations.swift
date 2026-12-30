//
//  RouterService+Operations.swift
//  StaticRouteHelper
//

import AppKit
import Combine
import Darwin
import Foundation
import Network
import SecureXPC
import SwiftData

extension RouterService {
    // MARK: - Batch & Auto-Restore Operations (SwiftData path – macOS 14+)

    /// 批量路由操作结果
    @available(macOS 14, *)
    struct BatchRouteResult {
        let succeeded: Int
        let failures: [(rule: RouteRule, error: String)]

        var hasFailures: Bool { !failures.isEmpty }
    }

    static let autoRestoreEnabledKey = "autoRestoreRoutesEnabled"

    static var isAutoRestoreEnabled: Bool {
        if UserDefaults.standard.object(forKey: autoRestoreEnabledKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: autoRestoreEnabledKey)
    }

    /// 批量激活路由（跳过已激活项与旧版全局代理，支持传入全量规则执行同网段互斥）
    @available(macOS 14, *)
    @MainActor
    func activateRoutes(_ rules: [RouteRule], allRules: [RouteRule]? = nil) async -> BatchRouteResult {
        await runBatchRouteOperation(rules, allRules: allRules ?? rules, targetActive: true)
    }

    /// 批量停用路由（跳过未激活项，单条失败不中断其余路由）
    @available(macOS 14, *)
    @MainActor
    func deactivateRoutes(_ rules: [RouteRule], allRules: [RouteRule]? = nil) async -> BatchRouteResult {
        await runBatchRouteOperation(rules, allRules: allRules ?? rules, targetActive: false)
    }

    @available(macOS 14, *)
    @MainActor
    func runBatchRouteOperation(_ rules: [RouteRule], allRules: [RouteRule], targetActive: Bool) async -> BatchRouteResult {
        let targets = rules.filter { $0.isActive != targetActive && !(targetActive && $0.isLegacyGlobalProxy) }
        var succeeded = 0
        var failures: [(rule: RouteRule, error: String)] = []

        for rule in targets {
            do {
                if targetActive {
                    try await activateRoute(rule, allRules: allRules)
                } else {
                    try await deactivateRoute(rule, allRules: allRules)
                }
                rule.isActive = targetActive
                succeeded += 1
            } catch {
                failures.append((rule: rule, error: error.localizedDescription))
            }
        }

        RouteStateCalibrator.calibrate(rules: allRules, systemRoutes: SystemRouteReader.readRoutes())
        return BatchRouteResult(succeeded: succeeded, failures: failures)
    }

    /// 启动或网络变化校准后，静默自动恢复标记了 autoActivate 的未激活规则
    @available(macOS 14, *)
    @MainActor
    func autoRestoreRoutesIfNeeded(_ rules: [RouteRule], reason: String) async {
        guard Self.isAutoRestoreEnabled, !isAutoReinstallInProgress, !isAutoRestoring else { return }
        let onlineInterfaces = SystemRouteReader.interfaceNamesWithIPv4()
        let serviceMap = SystemProxyExecutor.hardwarePortDeviceMap()
        let newlyOnline = onlineInterfaces.subtracting(lastKnownOnlineInterfaces)
        lastKnownOnlineInterfaces = onlineInterfaces

        // 网口从离线变为在线（物理接入拿到 IP）时，仅解除该网口自启规则的手动停用/互斥锁定
        if !newlyOnline.isEmpty {
            for rule in rules where rule.autoActivate && !rule.isActive {
                if rule.proxyService.isEmpty {
                    manuallyDeactivatedIDs.remove(rule.id)
                } else if let bsdIf = serviceMap[rule.proxyService], !bsdIf.isEmpty, newlyOnline.contains(bsdIf) {
                    manuallyDeactivatedIDs.remove(rule.id)
                }
            }
        }
        let now = Date()
        guard !newlyOnline.isEmpty || reason == "retry" || reason == "autoToggle" || now.timeIntervalSince(lastAutoRestoreAt) >= 3.0 else { return }

        // 绑定了网卡服务的规则必须硬件在线且已拿到 IPv4；直连静态路由永远优先于代理分流
        let candidates = rules.filter { rule in
            guard rule.autoActivate && !rule.isActive && !rule.isLegacyGlobalProxy && !manuallyDeactivatedIDs.contains(rule.id) else { return false }
            if !rule.proxyService.isEmpty {
                guard let bsdIf = serviceMap[rule.proxyService], !bsdIf.isEmpty, onlineInterfaces.contains(bsdIf) else { return false }
            }
            return rule.isProxyRule || helperStatus == .installed
        }.sorted { lhs, rhs in !lhs.isProxyRule && rhs.isProxyRule }
        guard !candidates.isEmpty else { return }

        isAutoRestoring = true; lastAutoRestoreAt = now
        defer { isAutoRestoring = false }
        // 收集已激活直连静态路由覆盖的网段，防止自启代理规则逆向挤掉在线直连通道
        var coveredDirectCIDRs: Set<String> = rules.reduce(into: []) { acc, r in
            if r.isActive && !r.isProxyRule { acc.formUnion(r.exactCIDRKeys) }
        }
        var restoredCount = 0; var hadFailure = false
        for rule in candidates {
            if rule.isProxyRule && !rule.exactCIDRKeys.isDisjoint(with: coveredDirectCIDRs) {
                continue
            }
            // 代理分流自启前 300ms 非阻塞 TCP 探活，上游端口未就绪时不自动激活
            if rule.isProxyRule && rule.isSplitProxy && rule.proxyPort > 0 && RouteValidator.isValidIPv4(rule.gateway) {
                let host = rule.gateway; let port = rule.proxyPort
                let reachable = await Task.detached(priority: .utility) {
                    if case .reachable = RouteHealthInspector.probeTCPPort(host: host, port: port, timeoutMs: 300) { return true }
                    return false
                }.value
                if !reachable {
                    AppLog.persistence.info("[AutoRestore] 代理端口 \(host, privacy: .public):\(port) 未就绪，跳过自启")
                    continue
                }
            }
            do {
                try await activateRoute(rule, allRules: rules)
                rule.isActive = true; restoredCount += 1
                if !rule.isProxyRule { coveredDirectCIDRs.formUnion(rule.exactCIDRKeys) }
            } catch {
                hadFailure = true
                AppLog.persistence.info("[AutoRestore] 恢复规则跳过/失败（\(reason, privacy: .public)）：\(error.localizedDescription, privacy: .public)")
            }
        }
        if restoredCount > 0 { AppLog.persistence.info("[AutoRestore] 已自动恢复 \(restoredCount) 条规则（\(reason, privacy: .public)）") }
        // DHCP 刚分配 IP 瞬间直连子网路由可能尚未就绪，失败时安排 1 次 2 秒延迟补试
        if hadFailure && reason != "retry" {
            autoRestoreRetryTask?.cancel()
            autoRestoreRetryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.autoRestoreRoutesIfNeeded(rules, reason: "retry")
            }
        }
    }

    // MARK: - System Routes

    /// 刷新系统路由表（通过 PF_ROUTE socket 读取内核路由表）
    @MainActor
    func refreshSystemRoutes() async {
        systemRoutes = SystemRouteReader.readRoutes()
    }

    // MARK: - Helper Management

    /// 安装 Helper 工具 — delegates entirely to PrivilegedHelperManager.
    /// The caller specifies which install method the user selected.
    @MainActor
    func installHelper(method: InstallMethod) async throws -> InstallResult {
        let result = try await helperManager.install(method: method)
        // Refresh published helperStatus after install attempt
        helperStatus = Self.resolveInstallationState(
            activeMethod: helperManager.activeMethod,
            isPendingApproval: helperManager.isPendingApproval,
            constants: sharedConstants
        )
        return result
    }

    /// 卸载 Helper 工具 — delegates entirely to PrivilegedHelperManager.
    @MainActor
    func uninstallHelper() async throws {
        try await helperManager.uninstall()
        helperStatus = Self.resolveInstallationState(
            activeMethod: helperManager.activeMethod,
            isPendingApproval: helperManager.isPendingApproval,
            constants: sharedConstants
        )
    }

    /// 清理恢复弹窗状态。
    @MainActor
    func clearSMAppServiceRecoveryState() {
        smAppServiceRecoveryState = nil
    }

    /// 自动重装 SMAppService helper（先卸载后安装）。
    /// 仅用于 SMAppService XPC 异常的恢复路径。
    @MainActor
    func autoReinstallSMAppServiceHelper() async throws {
        guard !isAutoReinstallInProgress else {
            throw RouterError.helperRecoveryInProgress
        }

        guard helperManager.activeMethod == .smAppService else {
            throw RouterError.helperRecoveryFailed("当前 helper 并非由 SMAppService 管理")
        }

        isAutoReinstallInProgress = true
        smAppServiceRecoveryState = nil
        defer { isAutoReinstallInProgress = false }

        do {
            try await helperManager.forceUninstallWithAppleScriptForRecovery()
            helperStatus = Self.resolveInstallationState(
                activeMethod: helperManager.activeMethod,
                isPendingApproval: helperManager.isPendingApproval,
                constants: sharedConstants
            )
        } catch {
            throw RouterError.helperRecoveryFailed("强制卸载失败：\(error.localizedDescription)")
        }

        // osascript 强制卸载后等待系统状态传播，再进行安装。
        try? await Task.sleep(nanoseconds: 800_000_000)

        let firstInstallResult = try await installHelper(method: .smAppService)
        checkHelperLaunchdHealth()
        switch firstInstallResult {
        case .success:
            return
        case .failed(let error):
            // 对常见瞬态失败（Operation not permitted）进行一次延迟重试。
            if shouldRetrySMAppServiceInstall(after: error) {
                try? await Task.sleep(nanoseconds: 800_000_000)
                let secondInstallResult = try await installHelper(method: .smAppService)
                switch secondInstallResult {
                case .success:
                    return
                case .failed(let secondError):
                    throw RouterError.helperRecoveryFailed(recoveryInstallFailureMessage(from: secondError))
                }
            }

            throw RouterError.helperRecoveryFailed(recoveryInstallFailureMessage(from: error))
        }
    }

    /// 向 ProxyBypassManager 注册特权兜底执行器（仅在后台线程降级调用，带 5 秒超时保护，绝不阻塞主线程）
    @available(macOS 14, *)
    func installPrivilegedBypassExecutor() {
        final class AtomicFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
            func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
        }
        ProxyBypassManager.setPrivilegedBypassExecutor { [weak self] service, domains in
            guard let self, !Thread.isMainThread else { return false }
            let client: XPCClient
            switch self.helperManager.activeMethod {
            case .smJobBless: client = self.jobBlessXPCClient
            case .smAppService: client = self.appServiceXPCClient
            case nil: return false
            }
            let sem = DispatchSemaphore(value: 0)
            let ok = AtomicFlag()
            let req = ProxyBypassRequest(service: service, domains: domains)
            client.sendMessage(req, to: SharedConstant.proxyBypassRoute) { res in
                if case .success(let reply) = res { ok.set(reply.success) }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 5.0)
            return ok.get()
        }
    }

}
