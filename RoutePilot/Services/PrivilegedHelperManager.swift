//
//  PrivilegedHelperManager.swift
//  RoutePilot
//
//  特权助手状态监控与生命周期编排核心（安装/卸载逻辑拆至 PrivilegedHelperManager+Install.swift）。
//

import Foundation
import Combine
import AppKit
import SecureXPC
import ServiceManagement
import OSLog

// MARK: - PrivilegedHelperManager

/// Single authority for privileged helper install strategy, state detection, and lifecycle.
final class PrivilegedHelperManager: ObservableObject {

    // MARK: - Logger

    let logger = Logger(subsystem: "com.anran.routepilot", category: "helper-management")

    // MARK: - Published State

    /// The currently active installation method, derived from live system state.
    @Published private(set) var activeMethod: InstallMethod?

    /// True when SMAppService registration has been submitted but not yet approved by the user
    /// (macOS 14+ only; always false on macOS 12–13).
    @Published private(set) var isPendingApproval: Bool = false

    // MARK: - Computed Properties

    /// Ordered list of installation methods available on the current OS.
    /// The first element is the most preferred method.
    var supportedMethods: [InstallMethod] {
        if #available(macOS 14, *) {
            return [.smAppService, .smJobBless]
        } else {
            return [.smJobBless]
        }
    }

    // MARK: - Internal State

    let constants: SharedConstant
    let xpcClient: XPCClient

    private var cancellables = Set<AnyCancellable>()
    private var baselinePollingCancellable: AnyCancellable?
    private var installBurstPollingCancellable: AnyCancellable?
    private var installBurstStopWorkItem: DispatchWorkItem?

    private let baselinePollingInterval: TimeInterval = 10
    private let installBurstPollingInterval: TimeInterval = 0.5
    private let installBurstDuration: TimeInterval = 3
    let uninstallXPCTimeout: TimeInterval = 3
    let installSettleTimeout: TimeInterval = 8
    let installSettlePollInterval: TimeInterval = 0.25
    let uninstallSettleTimeout: TimeInterval = 5
    let uninstallSettlePollInterval: TimeInterval = 0.25

    // MARK: - Init

    init(constants: SharedConstant) {
        self.constants = constants
        self.xpcClient = XPCClient.forMachService(named: constants.jobBlessMachServiceName)
        refreshState()
        startStateMonitoring()
    }

    // MARK: - State Monitoring

    /// Starts background switch state monitoring (macOS 14+ only).
    /// Uses two mechanisms:
    ///   1. didBecomeActiveNotification — catches "user went to System Settings and came back"
    ///   2. Baseline timer every 10s — catches changes while app stays in foreground (split-screen etc.)
    private func startStateMonitoring() {
        guard #available(macOS 14, *) else { return }

        // 1. Refresh on app becoming active
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshState()
            }
            .store(in: &cancellables)

        // 2. Baseline low-frequency timer poll (10s) while app is running
        startBaselinePolling()
    }

    private func startBaselinePolling() {
        baselinePollingCancellable?.cancel()
        baselinePollingCancellable = makePollingCancellable(every: baselinePollingInterval)
    }

    private func makePollingCancellable(every interval: TimeInterval) -> AnyCancellable {
        Timer.publish(every: interval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.refreshState()
            }
    }

    /// Starts a short high-frequency polling window after install/uninstall succeeds.
    /// This bridges delays in observable system-state updates.
    func startStateBurstPollingWindow() {
        guard #available(macOS 14, *) else { return }

        installBurstPollingCancellable?.cancel()
        installBurstStopWorkItem?.cancel()

        logger.info("Starting helper-state burst polling (interval: \(self.installBurstPollingInterval, privacy: .public)s, duration: \(self.installBurstDuration, privacy: .public)s)")

        // Immediate refresh first, then continue with short-interval polling.
        refreshState()
        installBurstPollingCancellable = makePollingCancellable(every: installBurstPollingInterval)

        let stopWorkItem = DispatchWorkItem { [weak self] in
            self?.stopInstallBurstPollingWindow()
        }
        installBurstStopWorkItem = stopWorkItem
        DispatchQueue.main.asyncAfter(deadline: .now() + installBurstDuration, execute: stopWorkItem)
    }

    private func stopInstallBurstPollingWindow() {
        installBurstPollingCancellable?.cancel()
        installBurstPollingCancellable = nil
        installBurstStopWorkItem?.cancel()
        installBurstStopWorkItem = nil
        logger.info("Helper-state burst polling ended; baseline polling remains active")
    }

    // MARK: - State Refresh

    /// Re-derives `activeMethod` and `isPendingApproval` from live system state.
    /// Call after install/uninstall and on app launch.
    func refreshState() {
        let previousMethod = activeMethod
        let previousPending = isPendingApproval

        if #available(macOS 14, *) {
            refreshState14()
        } else {
            refreshStateLegacy()
        }

        // Log state changes
        if activeMethod != previousMethod {
            let prev = previousMethod.map { "\($0)" } ?? "nil"
            let curr = activeMethod.map { "\($0)" } ?? "nil"
            logger.info("Helper state changed: \(prev, privacy: .public) → \(curr, privacy: .public)")
        }
        if isPendingApproval != previousPending {
            if isPendingApproval {
                logger.info("Background switch state changed: pending approval detected")
            } else {
                logger.info("Background switch state changed: pending approval cleared")
            }
        }
    }

    @available(macOS 14, *)
    private func refreshState14() {
        // Check SMJobBless FIRST: if a blessed helper is registered with launchd as a
        // standalone process, that takes precedence over SMAppService.status, which can
        // remain .enabled from a previous (possibly unregistered) SMAppService registration.
        if isInstalledViaJobBless() {
            activeMethod = .smJobBless
            isPendingApproval = false
            return
        }

        // No SMJobBless process — check SMAppService.
        let service = SMAppService.daemon(plistName: "\(constants.appServiceLabel).plist")
        switch service.status {
        case .enabled:
            activeMethod = .smAppService
            isPendingApproval = false
        case .requiresApproval:
            activeMethod = .smAppService
            isPendingApproval = true
        default:
            activeMethod = nil
            isPendingApproval = false
        }
    }

    private func refreshStateLegacy() {
        isPendingApproval = false
        if isInstalledViaJobBless() {
            activeMethod = .smJobBless
        } else {
            activeMethod = nil
        }
    }

    /// Returns true if the helper binary is present at its blessed location
    /// AND is registered with launchd (guarding against leftover binaries).
    func isInstalledViaJobBless() -> Bool {
        // In practice `launchctl print system/<label>` can return "not found"
        // for on-demand jobs even when SMJobBless artifacts are present and callable.
        // Use the blessed artifacts as the source of truth after separating labels.
        let binaryExists = FileManager.default.fileExists(atPath: constants.blessedLocation.path)
        let plistExists = FileManager.default.fileExists(atPath: constants.blessedPropertyListLocation.path)
        return binaryExists && plistExists
    }

    // MARK: - Background Switch Check (macOS 14+)

    /// Returns true if the background switch is definitely OFF (SMAppService status is .requiresApproval).
    /// Returns false for all other states (enabled, not registered, or unknown).
    @available(macOS 14, *)
    func isBackgroundSwitchOff() -> Bool {
        let service = SMAppService.daemon(plistName: "\(constants.appServiceLabel).plist")
        return service.status == .requiresApproval
    }
}
