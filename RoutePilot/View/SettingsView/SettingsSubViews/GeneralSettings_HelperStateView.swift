//
//  GeneralSettings_HelperStateView.swift
//  StaticRouteHelper
//

import Foundation
import SwiftUI
import ServiceManagement

struct GeneralSettings_HelperStateView: View {
    @EnvironmentObject private var routerService: RouterService

    // MARK: - State

    /// Controls the install method chooser sheet (macOS 14+ only).
    @State private var showChooser = false

    /// Controls the system settings guidance alert.
    @State private var showBackgroundSwitchAlert = false

    /// True immediately after an install completes, cleared once the pending-approval
    /// alert has been shown (or if approval is no longer needed).
    @State private var pendingApprovalAlertArmed = false
    @State private var isInstalling = false

    /// Persisted user preference for install method (macOS 14+ only).
    @AppStorage("preferredInstallMethod") private var preferredInstallMethodRaw: String = "smAppService"

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                helperStateIcon
                    .font(.system(size: 14, weight: .semibold))
                Text(String(localized: "settings.helper.state.label"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(RouterTheme.inkPrimary)
                if let methodText = activationMethodText {
                    Text(methodText)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(RouterTheme.inkSecondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .lineLimit(1)
                }
                Spacer()
                if routerService.helperStatus == .installed {
                    HStack(spacing: 4.5) {
                        Circle().fill(RouterTheme.success).frame(width: 6, height: 6)
                        Text(installButtonText)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(RouterTheme.success)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RouterTheme.successSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Button {
                        installOrUpgradeHelper()
                    } label: {
                        Text(installButtonText)
                    }
                    .disabled(isInstallButtonDisabled)
                    .buttonStyle(SettingsCompactButtonStyle(prominent: !isInstallButtonDisabled))
                }
            }

            Text(helperStateFooter)
                .font(.system(size: 11.5))
                .foregroundStyle(RouterTheme.inkSecondary)

            if shouldShowOpenSystemSettingsButton {
                Button {
                    openSystemSettingsForLoginItems()
                } label: {
                    Label(
                        String(localized: "settings.helper.pending_activation.open_settings"),
                        systemImage: "arrow.up.right.square"
                    )
                    .font(.footnote)
                }
                .buttonStyle(SettingsCompactButtonStyle())
            }
        }
        // Install method chooser sheet (macOS 14+ only; noop on 12–13 since showChooser stays false).
        .background(
            ChooserSheetPresenter(
                isPresented: $showChooser,
                preferredMethodRaw: $preferredInstallMethodRaw,
                onInstall: { method in
                    preferredInstallMethodRaw = method.rawStorageValue
                    showChooser = false
                    performInstall(method: method)
                },
                onCancel: { showChooser = false }
            )
        )
        // Background switch guidance alert.
        .alert(
            String(localized: "settings.helper.background_switch.alert.title"),
            isPresented: $showBackgroundSwitchAlert
        ) {
            Button(String(localized: "settings.helper.background_switch.alert.open_settings")) {
                if #available(macOS 13, *) {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            Button(String(localized: "settings.helper.background_switch.alert.cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "settings.helper.background_switch.alert.message"))
        }
        // Post-install: show background switch alert if isPendingApproval becomes true
        // while the armed flag is set (i.e. we just performed an install).
        .onChange(of: routerService.helperManager.isPendingApproval) { _, newValue in
            if newValue && pendingApprovalAlertArmed {
                pendingApprovalAlertArmed = false
                showBackgroundSwitchAlert = true
            } else if !newValue {
                pendingApprovalAlertArmed = false
            }
        }
    }

    // MARK: - Computed Properties

    private var installButtonText: String {
        switch routerService.helperStatus {
        case .installed: return String(localized: "settings.helper.button.installed")
        case .pendingActivation: return String(localized: "settings.helper.button.pending_activation")
        case .needUpgrade: return String(localized: "settings.helper.button.upgrade")
        case .notCompatible: return String(localized: "settings.helper.button.repair")
        case .notInstalled: return String(localized: "settings.helper.button.install")
        }
    }

    private var isInstallButtonDisabled: Bool {
        if isInstalling { return true }
        switch routerService.helperStatus {
        case .installed, .pendingActivation:
            return true
        case .needUpgrade, .notCompatible, .notInstalled:
            return false
        }
    }

    private var helperStateFooter: String {
        switch routerService.helperStatus {
        case .installed:
            return String(localized: "settings.helper.footer.installed")
        case .pendingActivation:
            return String(localized: "settings.helper.footer.pending_activation")
        case .needUpgrade:
            return String(localized: "settings.helper.footer.needs_upgrade")
        case .notCompatible:
            return String(localized: "settings.helper.footer.not_compatible")
        case .notInstalled:
            return String(localized: "settings.helper.footer.not_installed")
        }
    }

    private var helperStateIcon: some View {
        switch routerService.helperStatus {
        case .installed:
            return Image(systemName: "checkmark.circle.fill").foregroundStyle(RouterTheme.success)
        case .pendingActivation:
            return Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(RouterTheme.warning)
        case .needUpgrade, .notCompatible:
            return Image(systemName: "exclamationmark.circle.fill").foregroundStyle(RouterTheme.warning)
        case .notInstalled:
            return Image(systemName: "x.circle.fill").foregroundStyle(RouterTheme.danger)
        }
    }

    /// Returns a localized string describing the active installation method.
    /// Only non-nil when helper is installed or pending activation.
    private var activationMethodText: String? {
        switch routerService.helperStatus {
        case .installed, .pendingActivation:
            break
        case .needUpgrade, .notCompatible, .notInstalled:
            return nil
        }

        if routerService.helperManager.isPendingApproval {
            return String(localized: "settings.helper.footer.installed.method.pending_approval")
        }

        switch routerService.helperManager.activeMethod {
        case .smAppService:
            return String(localized: "settings.helper.footer.installed.method.smappservice")
        case .smJobBless:
            return String(localized: "settings.helper.footer.installed.method.smjobbless")
        case nil:
            return nil
        }
    }

    private var shouldShowOpenSystemSettingsButton: Bool {
        guard #available(macOS 13, *) else { return false }
        return routerService.helperStatus == .pendingActivation || routerService.helperManager.isPendingApproval
    }

    // MARK: - Actions

    /// Entry point for install button tap.
    private func installOrUpgradeHelper() {
        if #available(macOS 14, *) {
            // macOS 14+: directly install via SMAppService (avoid two-step chooser)
            performInstall(method: .smAppService)
        } else {
            // macOS 12–13: directly install via SMJobBless
            performInstall(method: .smJobBless)
        }
    }

    /// Execute the actual install for the given method, with background switch pre-check.
    private func performInstall(method: InstallMethod) {
        guard !isInstalling else { return }
        if #available(macOS 14, *), method == .smAppService {
            // Pre-check: if background switch is definitely off, guide user first
            if routerService.helperManager.isBackgroundSwitchOff() {
                showBackgroundSwitchAlert = true
                return
            }
        }
        // Arm the pending-approval watch so we can show the alert if the background
        // switch turns out to be off after the install completes (detected via polling).
        isInstalling = true
        pendingApprovalAlertArmed = true
        Task {
            defer { isInstalling = false }
            do {
                _ = try await routerService.installHelper(method: method)
            } catch {
                pendingApprovalAlertArmed = false
                // Errors surface via helperStatus; no-op here
            }
        }
    }

    private func openSystemSettingsForLoginItems() {
        guard #available(macOS 13, *) else { return }
        SMAppService.openSystemSettingsLoginItems()
    }
}
