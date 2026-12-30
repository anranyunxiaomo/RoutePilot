//
//  PrivilegedHelperManager+Install.swift
//  RoutePilot
//
//  特权助手安装、卸载、强删恢复与状态结算逻辑。
//

import Foundation
import SecureXPC
import Blessed
import Authorized
import ServiceManagement
import OSLog

extension PrivilegedHelperManager {
    // MARK: - install(method:)

    /// Installs the helper using the specified method.
    @MainActor
    func install(method: InstallMethod) async throws -> InstallResult {
        logger.info("Installing helper via \(method == .smAppService ? "SMAppService" : "SMJobBless", privacy: .public)")

        let result: InstallResult
        if #available(macOS 14, *), method == .smAppService {
            result = try await installViaAppService()
        } else {
            result = try await installViaJobBless()
        }

        switch result {
        case .success(let m):
            logger.info("Helper installed successfully via \(m == .smAppService ? "SMAppService" : "SMJobBless", privacy: .public)")
            startStateBurstPollingWindow()
        case .failed(let error):
            logger.error("Helper installation failed: \(error.localizedDescription, privacy: .public)")
        }

        return result
    }

    @available(macOS 14, *)
    @MainActor
    private func installViaAppService() async throws -> InstallResult {
        let service = SMAppService.daemon(plistName: "\(constants.appServiceLabel).plist")
        do {
            try service.register()
            refreshState()
            return .success(method: .smAppService)
        } catch {
            refreshState()
            return .failed(error: error)
        }
    }

    /// SMJobBless installation (macOS 14+ fallback/user choice).
    @MainActor
    private func installViaJobBless() async throws -> InstallResult {
        await cleanupSMAppServiceRegistrationIfAny(reason: "before SMJobBless install")

        do {
            try await Self._blessedShared.authorizeAndBless(
                message: "Install Helper to modify system route",
                icon: nil
            )
            await cleanupSMAppServiceRegistrationIfAny(reason: "after SMJobBless install")

            switch await waitForJobBlessInstallToSettle() {
            case .succeeded:
                return .success(method: .smJobBless)
            case .conflictingSMAppService:
                logger.error("SMJobBless install conflict: system job became SMAppService-submitted")
                return .failed(error: PrivilegedHelperError.conflictingServiceRegistration)
            case .timedOut:
                logger.error("SMJobBless install verification failed: state did not settle within timeout")
                return .failed(error: PrivilegedHelperError.smJobBlessVerificationFailed)
            }
        } catch AuthorizationError.canceled {
            return .failed(error: AuthorizationError.canceled)
        } catch {
            return .failed(error: error)
        }
    }

    @MainActor
    private func waitForJobBlessInstallToSettle() async -> JobBlessInstallVerification {
        let deadline = Date().addingTimeInterval(installSettleTimeout)
        while Date() < deadline {
            refreshState()
            if activeMethod == .smJobBless { return .succeeded }
            if await isSMAppServiceSubmittedSystemJobPresent() || activeMethod == .smAppService {
                return .conflictingSMAppService
            }
            try? await Task.sleep(nanoseconds: UInt64(installSettlePollInterval * 1_000_000_000))
        }
        refreshState()
        if activeMethod == .smAppService { return .conflictingSMAppService }
        if await isSMAppServiceSubmittedSystemJobPresent() { return .conflictingSMAppService }
        return .timedOut
    }

    // MARK: - uninstall()

    /// Recovery-only path: force uninstall helper via AppleScript.
    @MainActor
    func forceUninstallWithAppleScriptForRecovery() async throws {
        logger.info("Force-uninstalling helper via osascript for recovery")
        try await uninstallForciblyWithAppleScript()
        refreshState()
        startStateBurstPollingWindow()
    }

    /// Uninstalls the helper using the path matching `activeMethod`.
    @MainActor
    func uninstall() async throws {
        logger.info("Uninstalling helper (activeMethod: \(self.activeMethod.map { "\($0)" } ?? "nil", privacy: .public))")
        defer { refreshState() }

        switch activeMethod {
        case .smAppService:
            if #available(macOS 14, *) {
                if isPendingApproval, isBackgroundSwitchOff() {
                    logger.info("Uninstalling pending-approval helper via osascript path")
                    try await uninstallForciblyWithAppleScript()
                } else {
                    let service = SMAppService.daemon(plistName: "\(constants.appServiceLabel).plist")
                    try await service.unregister()
                    logger.info("Helper unregistered via SMAppService")
                }
            }

        case .smJobBless:
            logger.info("Uninstalling helper (SMJobBless) via XPC")
            do {
                try await sendUninstallRequestWithTimeout()
                logger.info("Helper XPC uninstall request completed successfully")
            } catch {
                logger.warning("XPC uninstall failed (\(error.localizedDescription, privacy: .public)); trying forced removal via osascript")
                try await uninstallForciblyWithAppleScript()
                startStateBurstPollingWindow()
                return
            }

            if await waitForJobBlessUninstallToSettle() {
                logger.info("SMJobBless uninstall state settled after XPC request")
            } else {
                logger.warning("SMJobBless uninstall did not settle in \(self.uninstallSettleTimeout, privacy: .public)s; falling back to osascript")
                try await uninstallForciblyWithAppleScript()
            }

        case nil:
            logger.info("Uninstall called but no active method — no-op")
        }

        startStateBurstPollingWindow()
    }

    @MainActor
    private func sendUninstallRequestWithTimeout() async throws {
        logger.info("Sending helper XPC uninstall request with timeout \(self.uninstallXPCTimeout, privacy: .public)s")

        try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var finished = false
            let finish: (Result<Void, Error>) -> Void = { result in
                lock.lock(); defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                switch result {
                case .success: continuation.resume(returning: ())
                case .failure(let error): continuation.resume(throwing: error)
                }
            }

            let timeoutSeconds = self.uninstallXPCTimeout
            let timeoutWorkItem = DispatchWorkItem { finish(.failure(PrivilegedHelperError.xpcUninstallTimedOut(timeoutSeconds))) }
            DispatchQueue.main.asyncAfter(deadline: .now() + uninstallXPCTimeout, execute: timeoutWorkItem)

            xpcClient.send(to: SharedConstant.uninstallRoute) { response in
                timeoutWorkItem.cancel()
                switch response {
                case .success: finish(.success(()))
                case .failure(let error): finish(.failure(error))
                }
            }
        }
    }

    @MainActor
    private func waitForJobBlessUninstallToSettle() async -> Bool {
        let deadline = Date().addingTimeInterval(uninstallSettleTimeout)
        while Date() < deadline {
            refreshState()
            if !isInstalledViaJobBless() { return true }
            try? await Task.sleep(nanoseconds: UInt64(uninstallSettlePollInterval * 1_000_000_000))
        }
        return false
    }

    @MainActor
    private func uninstallForciblyWithAppleScript() async throws {
        let plist = constants.blessedPropertyListLocation.path
        let binary = constants.blessedLocation.path
        let label = constants.helperToolLabel
        let shellScript = "launchctl unload '\(plist)'; rm -f '\(plist)' '\(binary)'"
        let appleScript = "do shell script \"\(shellScript)\" with administrator privileges"
        logger.info("Forced removal via osascript: \(shellScript, privacy: .public)")

        let (status, errMsg) = try await Task.detached(priority: .userInitiated) { () -> (Int32, String) in
            let task = Process(); let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); task.arguments = ["-e", appleScript]
            task.standardOutput = FileHandle.nullDevice; task.standardError = pipe
            try task.run()
            let errData = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return (task.terminationStatus, String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown error")
        }.value

        if status != 0 {
            logger.error("Forced removal failed (exit \(status)): \(errMsg, privacy: .public)")
            throw PrivilegedHelperError.forcedRemovalFailed(errMsg)
        }
        logger.info("Forced removal succeeded for \(label, privacy: .public)")

        if #available(macOS 13, *) {
            let service = SMAppService.daemon(plistName: "\(constants.appServiceLabel).plist")
            try? await service.unregister()
        }
    }

    @MainActor
    private func cleanupSMAppServiceRegistrationIfAny(reason: String) async {
        guard #available(macOS 13, *) else { return }
        let service = SMAppService.daemon(plistName: "\(constants.appServiceLabel).plist")
        let status = service.status
        guard status != .notRegistered else { return }
        logger.info("Cleaning SMAppService registration (reason: \(reason, privacy: .public), status: \(String(describing: status), privacy: .public))")
        try? await service.unregister()
    }

    private func runLaunchctl(_ arguments: [String]) async -> (status: Int32, output: String) {
        await Task.detached(priority: .utility) {
            let process = Process(); let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl"); process.arguments = arguments
            process.standardOutput = pipe; process.standardError = pipe
            guard (try? process.run()) != nil else { return (-1, "") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        }.value
    }

    private func isSMAppServiceSubmittedSystemJobPresent() async -> Bool {
        let result = await runLaunchctl(["print", "system/\(constants.appServiceLabel)"])
        guard result.status == 0 else { return false }
        let bundleProgramMarker = "Contents/Library/LaunchServices/\(constants.helperToolLabel)"
        return result.output.contains("submitted by smd") || result.output.contains(bundleProgramMarker)
    }

    private enum JobBlessInstallVerification {
        case succeeded, conflictingSMAppService, timedOut
    }

    enum PrivilegedHelperError: LocalizedError {
        case forcedRemovalFailed(String)
        case xpcUninstallTimedOut(TimeInterval)
        case conflictingServiceRegistration
        case smJobBlessVerificationFailed

        var errorDescription: String? {
            switch self {
            case .forcedRemovalFailed(let msg): return "Uninstall failed: \(msg)"
            case .xpcUninstallTimedOut(let seconds): return "Uninstall request timed out after \(seconds)s"
            case .conflictingServiceRegistration: return "SMJobBless install conflict: SMAppService registration is still active"
            case .smJobBlessVerificationFailed: return "SMJobBless install did not become active"
            }
        }
    }

    private static let _blessedShared = Blessed.PrivilegedHelperManager.shared
}
