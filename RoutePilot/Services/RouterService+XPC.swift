//
//  RouterService+XPC.swift
//  StaticRouteHelper
//

import AppKit
import Combine
import Darwin
import Foundation
import Network
import SecureXPC
import SwiftData

/// 线程安全一次性 Continuation 封装，消除 Swift 6 并发闭包捕获告警
final class OnceBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func resume(with result: Result<T, Error>) {
        lock.lock()
        let cont = continuation; continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }
}

extension RouterService {
    // MARK: - Private Helpers

    /// 按当前激活方式选取对应 XPC 客户端
    func activeXPCClient() throws -> XPCClient {
        switch helperManager.activeMethod {
        case .smJobBless: return jobBlessXPCClient
        case .smAppService: return appServiceXPCClient
        case nil: throw RouterError.helperNotAvailable
        }
    }

    /// 发送 RouteWriteRequest 并等待回复
    func sendCommandWithReply(_ request: RouteWriteRequest) async throws -> RouteWriteReply {
        do {
            let selectedClient = try activeXPCClient()
            return try await withCheckedThrowingContinuation { continuation in
                let box = OnceBox(continuation)
                DispatchQueue.global().asyncAfter(deadline: .now() + 10.0) {
                    box.resume(with: .failure(RouterError.xpcError("XPC 请求超时，请检查后台 Helper 状态")))
                }
                selectedClient.sendMessage(request, to: SharedConstant.commandRoute) { result in
                    switch result {
                    case .success(let reply):
                        box.resume(with: .success(reply))
                    case .failure(let error):
                        let routerError = RouterError.xpcError(error.localizedDescription)
                        self.maybePublishSMAppServiceRecovery(for: routerError)
                        box.resume(with: .failure(routerError))
                    }
                }
            }
        } catch let routerErr as RouterError {
            maybePublishSMAppServiceRecovery(for: routerErr)
            throw routerErr
        } catch {
            let routerError = RouterError.xpcError(error.localizedDescription)
            maybePublishSMAppServiceRecovery(for: routerError)
            throw routerError
        }
    }

    func maybePublishSMAppServiceRecovery(for error: RouterError) {
        guard case .xpcError(let message) = error, helperStatus == .installed,
              helperManager.activeMethod == .smAppService, !helperManager.isPendingApproval, !isAutoReinstallInProgress else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.helperStatus == .installed, self.helperManager.activeMethod == .smAppService, !self.helperManager.isPendingApproval else { return }
            self.smAppServiceRecoveryState = SMAppServiceRecoveryState(errorMessage: message, canAutoReinstall: true)
        }
    }

    func shouldRetrySMAppServiceInstall(after error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        return message.contains("operation not permitted") || message.contains("not permitted")
    }

    func recoveryInstallFailureMessage(from error: Error) -> String {
        if shouldRetrySMAppServiceInstall(after: error) {
            return "安装失败：\(error.localizedDescription)。请确认应用位于 /Applications 且签名可用，然后重试。"
        }
        return "安装失败：\(error.localizedDescription)"
    }

    /// 启动恢复或手机拔线失活对账后，重装存活规则的本地 PAC 脚本并清理失活服务的系统代理与孤儿 utun 路由
    @available(macOS 14, *)
    @MainActor
    func reconcileProxyRuntime(allRules: [RouteRule], droppedServices: Set<String> = []) async {
        let activeProxies = allRules.filter { $0.isSplitProxy && $0.isActive }
        var servicesToSync = droppedServices
        for r in activeProxies where !r.proxyService.isEmpty {
            servicesToSync.insert(r.proxyService)
        }
        for svc in servicesToSync {
            let activeForSvc = activeProxies.filter { $0.proxyService == svc }.map(ProxyRuleSnapshot.init)
            try? await SystemProxyExecutor.syncProxyStateAsync(for: svc, activeSnapshots: activeForSvc)
        }
        if !activeProxies.isEmpty || !droppedServices.isEmpty {
            try? await syncTunTransparentProxy(activeProxyRules: activeProxies)
        }
    }

    /// 退出干净撤场（2.5s 超时保护）：停止全部 tun2socks、关闭本应用 PAC 与清理非保留绕过项，保留内核纯 L3 静态路由及其绕过项
    @available(macOS 14, *)
    func performCleanShutdownIfNeeded(activeProxyServices: Set<String>, preservedStaticCIDRs: [String] = []) {
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { sem.signal() }
            if let self, self.helperStatus == .installed, let client = try? self.activeXPCClient() {
                let xpcSem = DispatchSemaphore(value: 0)
                let stopReq = TunProxyRequest(start: false, binaryPath: "", instances: [])
                client.sendMessage(stopReq, to: SharedConstant.tunProxyRoute) { _ in xpcSem.signal() }
                _ = xpcSem.wait(timeout: .now() + 0.8)
            }
            for svc in activeProxyServices where !svc.isEmpty {
                let key = SystemProxyExecutor.serviceKey(for: svc)
                ProxyBypassManager.turnOffManagedAutoProxyIfOwned(service: svc, serviceKey: key, runner: SystemProxyExecutor.runNetworkSetup)
                ProxyBypassManager.turnOffManagedManualProxiesIfOwned(service: svc, runner: SystemProxyExecutor.runNetworkSetup)
            }
            let onlineServices = SystemProxyExecutor.listNetworkServices()
            ProxyBypassManager.cleanupAllManagedBypassOnQuit(
                onlineServices: onlineServices,
                preservingCIDRs: preservedStaticCIDRs,
                runner: SystemProxyExecutor.runNetworkSetup
            )
        }
        _ = sem.wait(timeout: .now() + 2.5)
    }

    /// 同步多实例 utun + tun2socks 透明代理（自动绑定物理出口网卡并探测升级 SOCKS5）
    @available(macOS 14, *)
    func syncTunTransparentProxy(activeProxyRules: [RouteRule]) async throws {
        let specs = await ProxyTunnelCoordinator.buildInstanceSpecs(from: activeProxyRules)
        if specs.isEmpty {
            guard helperStatus == .installed else { return }
            let stopReq = TunProxyRequest(start: false, binaryPath: "", instances: [])
            try? await sendTunProxyCommand(stopReq)
            return
        }

        guard helperStatus == .installed else {
            throw RouterError.helperNotAvailable
        }
        guard let binPath = Bundle.main.resourceURL?.appendingPathComponent("tun2socks").path else {
            throw RouterError.routeWriteFailed("应用包内缺少 tun2socks 核心")
        }
        let startReq = TunProxyRequest(
            start: true,
            binaryPath: binPath,
            instances: specs
        )
        try await sendTunProxyCommand(startReq)
    }

    /// 发送 TunProxyRequest 给 RouteHelper 执行（带 10 秒超时保护）
    func sendTunProxyCommand(_ request: TunProxyRequest) async throws {
        let selectedClient = try activeXPCClient()
        let reply: TunProxyReply = try await withCheckedThrowingContinuation { continuation in
            let box = OnceBox(continuation)
            DispatchQueue.global().asyncAfter(deadline: .now() + 10.0) {
                box.resume(with: .failure(RouterError.xpcError("透明代理启动超时，请检查并在设置中重装 Helper")))
            }
            selectedClient.sendMessage(request, to: SharedConstant.tunProxyRoute) { result in
                switch result {
                case .success(let reply):
                    box.resume(with: .success(reply))
                case .failure(let error):
                    let routerError = RouterError.xpcError(error.localizedDescription)
                    self.maybePublishSMAppServiceRecovery(for: routerError)
                    box.resume(with: .failure(routerError))
                }
            }
        }

        if !reply.success {
            throw RouterError.routeWriteFailed(reply.errorMessage ?? "透明代理执行失败")
        }
    }

    /// 发送 RouteWriteRequest 并将失败回复映射为 routeWriteFailed 错误
    func sendCommand(_ request: RouteWriteRequest) async throws {
        let reply = try await sendCommandWithReply(request)
        if !reply.success {
            throw RouterError.routeWriteFailed(reply.errorMessage ?? "Unknown error")
        }
    }

    /// 检测 SMAppService 后台服务是否因覆盖安装导致 launchd LWCR 签名失效（spawn failed / exit 78）
    func checkHelperLaunchdHealth() {
        guard helperManager.activeMethod == .smAppService else {
            DispatchQueue.main.async { self.helperNeedsLWCRRepair = false }
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = ["print", "system/\(self?.sharedConstants.appServiceLabel ?? "com.anran.routepilot.service")"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            var needsRepair = false
            if (try? process.run()) != nil {
                process.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if out.contains("spawn failed") || out.contains("needs LWCR update") || out.contains("last exit code = 78") {
                    needsRepair = true
                }
            }
            DispatchQueue.main.async {
                self?.helperNeedsLWCRRepair = needsRepair
            }
        }
    }

    /// Refreshes helper manager state and safely updates helperStatus on the main queue.
    func refreshHelperStatusFromManager() {
        helperManager.refreshState()
        checkHelperLaunchdHealth()
        let nextState = Self.resolveInstallationState(
            activeMethod: helperManager.activeMethod,
            isPendingApproval: helperManager.isPendingApproval,
            constants: sharedConstants
        )
        DispatchQueue.main.async {
            if self.helperStatus != nextState {
                self.helperStatus = nextState
            }
        }
    }

    func enableHelperStatusFallbackPolling() {
        guard !isHelperStatusFallbackEnabled else { return }
        isHelperStatusFallbackEnabled = true

        // Run one immediate refresh so the UI is updated without waiting a full polling interval.
        refreshHelperStatusFromManager()

        helperStatusFallbackPollingCancellable = Timer.publish(
            every: helperStatusFallbackInterval,
            on: .main,
            in: .common
        )
        .autoconnect()
        .sink { [weak self] _ in
            self?.refreshHelperStatusFromManager()
        }
    }

    func observeAppActivationForHelperStatusRefresh() {
        appDidBecomeActiveCancellable = NotificationCenter.default
            .publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isHelperStatusFallbackEnabled else { return }
                self.refreshHelperStatusFromManager()
            }
    }

    /// 将指定网络服务置顶为 macOS 主出口（后台尝试本地执行，无权限时经由 Privileged Helper 10s 超时免密执行）
    @available(macOS 14, *)
    func promotePrimaryNetworkService(_ serviceName: String) async throws {
        let localResult: (ordered: [String], succeeded: Bool) = await Task.detached(priority: .userInitiated) {
            let all = SystemProxyExecutor.listNetworkServices()
            guard all.contains(serviceName) else { return ([], false) }
            let ordered = [serviceName] + all.filter { $0 != serviceName }
            let ok = (try? SystemProxyExecutor.runNetworkSetup(["-ordernetworkservices"] + ordered)) != nil
            return (ordered, ok)
        }.value

        guard !localResult.ordered.isEmpty else {
            throw RouterError.routeWriteFailed("未找到网络服务：\(serviceName)")
        }
        if !localResult.succeeded {
            let client = try activeXPCClient()
            let reply: ServiceOrderReply = try await withCheckedThrowingContinuation { cont in
                let box = OnceBox(cont)
                DispatchQueue.global().asyncAfter(deadline: .now() + 10.0) {
                    box.resume(with: .failure(RouterError.xpcError("调整网卡优先级超时，请检查后台 Helper 状态")))
                }
                client.sendMessage(ServiceOrderRequest(orderedServices: localResult.ordered), to: SharedConstant.serviceOrderRoute) { res in
                    switch res {
                    case .success(let r): box.resume(with: .success(r))
                    case .failure(let e): box.resume(with: .failure(RouterError.xpcError(e.localizedDescription)))
                    }
                }
            }
            guard reply.success else { throw RouterError.routeWriteFailed(reply.errorMessage ?? "调整网卡优先级失败") }
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        await refreshSystemRoutes()
        await MainActor.run { NetworkServiceManager.shared.refresh() }
    }
}
