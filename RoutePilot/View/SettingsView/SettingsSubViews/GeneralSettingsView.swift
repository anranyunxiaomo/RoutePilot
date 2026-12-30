//
//  GeneralSettingsView.swift
//  RoutePilot
//
//  Apple System Settings Inset Grouped 风格设置表单（通用 / 助手与备份）。
//

import Foundation
import SwiftUI
import ServiceManagement

/// 克制的 7pt 圆角原生设置按钮样式（替代满屏大胶囊）
struct SettingsCompactButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var destructive: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color = prominent ? .white : (destructive ? RouterTheme.danger : RouterTheme.inkPrimary)
        let bg: Color = prominent ? RouterTheme.opticalBlue : (destructive ? RouterTheme.dangerSoft : RouterTheme.surface)
        let border: Color = prominent ? .clear : (destructive ? RouterTheme.danger.opacity(0.28) : RouterTheme.hairlineBorder)
        configuration.label
            .font(.system(size: 11.5, weight: prominent ? .semibold : .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(bg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(border, lineWidth: 0.6))
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1.0) : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

struct GeneralSettingsView: View {
    var pane: SettingsPane = .general

    @EnvironmentObject private var routerService: RouterService
    @State private var showUninstallAlert = false
    @State private var showBackgroundSwitchAlert = false
    @State private var uninstallError: String? = nil
    @State private var showUninstallErrorAlert = false
    @State private var transferNotice: String? = nil
    @AppStorage(RouterService.autoRestoreEnabledKey) private var autoRestoreEnabled: Bool = true
    @AppStorage("menubar.enabled") private var showMenuBarExtra: Bool = true
    @AppStorage(ProxyBypassManager.staticRouteAutoBypassDefaultsKey) private var autoBypassStaticRoutes: Bool = true
    @AppStorage(PureL3RouteGuard.guardEnabledDefaultsKey) private var routeGuardEnabled: Bool = true
    @State private var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if pane == .general {
                automationSection
                coexistenceSection
            } else {
                helperDaemonSection
                backupAndDiagnosticsSection
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .alert(String(localized: "settings.helper.background_switch.alert.title"), isPresented: $showBackgroundSwitchAlert) {
            Button(String(localized: "settings.helper.background_switch.alert.open_settings")) {
                SMAppService.openSystemSettingsLoginItems()
            }
            Button(String(localized: "settings.helper.background_switch.alert.cancel"), role: .cancel) {}
        } message: { Text(String(localized: "settings.helper.background_switch.alert.message")) }
        .alert("配置备份与恢复", isPresented: Binding(get: { transferNotice != nil }, set: { if !$0 { transferNotice = nil } })) {
            Button("确定", role: .cancel) { transferNotice = nil }
        } message: { Text(transferNotice ?? "") }
        .alert(String(localized: "settings.helper.uninstall.error.title"), isPresented: $showUninstallErrorAlert) {
            Button(String(localized: "settings.helper.uninstall.error.ok"), role: .cancel) {}
        } message: { Text(uninstallError ?? "") }
    }

    // MARK: - 通用（启动与自动化）

    private var automationSection: some View {
        settingsSection(title: "启动与行为") {
            toggleRow(
                title: String(localized: "settings.automation.auto_restore.title"),
                hint: String(localized: "settings.automation.auto_restore.hint"),
                isOn: $autoRestoreEnabled
            )
            hairlineDivider
            toggleRow(
                title: String(localized: "settings.automation.launch_at_login.title"),
                hint: String(localized: "settings.automation.launch_at_login.hint"),
                isOn: Binding(
                    get: { launchAtLogin },
                    set: { newValue in
                        do {
                            if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            launchAtLogin = newValue
                        } catch {
                            AppLog.persistence.error("[Settings] 切换开机自启失败：\(error.localizedDescription, privacy: .public)")
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                )
            )
            hairlineDivider
            toggleRow(
                title: "在顶部菜单栏常驻控制图标",
                hint: "关闭主窗口后仍可在系统菜单栏一键切换规则与分组",
                isOn: $showMenuBarExtra
            )
            .onChange(of: showMenuBarExtra) { _, next in
                NotificationCenter.default.post(name: .menuBarVisibilityDidChange, object: next)
            }
        }
    }

    private var coexistenceSection: some View {
        settingsSection(title: "代理共存与路由守护") {
            toggleRow(
                title: "内网网段自动绕过系统代理",
                hint: "开启 Clash / VPN 系统代理时，自动将激活的内网网段加入系统绕过列表",
                isOn: $autoBypassStaticRoutes
            )
            .onChange(of: autoBypassStaticRoutes) { _, _ in
                Task { await RouteHealthInspector.shared.refreshAll() }
            }
            hairlineDivider
            toggleRow(
                title: "纯 L3 路由主权守护",
                hint: "当第三方 VPN 覆盖或删除内核静态路由时自动静默补回",
                isOn: $routeGuardEnabled
            )
        }
    }

    // MARK: - 特权路由助手

    private var helperDaemonSection: some View {
        settingsSection(title: "特权路由助手") {
            VStack(alignment: .leading, spacing: 10) {
                GeneralSettings_HelperStateView()
                hairlineDivider
                HStack(spacing: 8) {
                    Button(String(localized: "settings.helper.open_login_items")) {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                    .buttonStyle(SettingsCompactButtonStyle())

                    if routerService.helperManager.activeMethod == .smAppService {
                        Button(String(localized: "settings.helper.repair_reinstall")) {
                            Task { try? await routerService.autoReinstallSMAppServiceHelper() }
                        }
                        .buttonStyle(SettingsCompactButtonStyle())
                        .disabled(routerService.isAutoReinstallInProgress)
                    }
                    Spacer()
                    uninstallButton
                }
            }
            .padding(.vertical, 12)
        }
    }

    // MARK: - 配置备份与诊断

    private var backupAndDiagnosticsSection: some View {
        settingsSection(title: "配置备份与诊断") {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("规则、分组与网卡备注 (JSON)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(RouterTheme.inkPrimary)
                    Text("支持跨设备迁移静态路由、定向分流与网卡别名")
                        .font(.system(size: 11))
                        .foregroundStyle(RouterTheme.inkSecondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Button("导入…") {
                        transferNotice = RouteConfigTransfer.importViaOpenPanel(context: RoutePilotApp.sharedModelContainer.mainContext)
                    }
                    .buttonStyle(SettingsCompactButtonStyle())
                    Button("导出…") {
                        transferNotice = RouteConfigTransfer.exportViaSavePanel(context: RoutePilotApp.sharedModelContainer.mainContext)
                    }
                    .buttonStyle(SettingsCompactButtonStyle())
                }
            }
            .padding(.vertical, 11)

            hairlineDivider

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("诊断日志归档")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(RouterTheme.inkPrimary)
                    Text(String(localized: "diagnostics.export.hint"))
                        .font(.system(size: 11))
                        .foregroundStyle(RouterTheme.inkSecondary)
                }
                Spacer()
                Button(String(localized: "diagnostics.export.menu")) {
                    DiagnosticsExporter.exportViaSavePanel()
                }
                .buttonStyle(SettingsCompactButtonStyle())
            }
            .padding(.vertical, 11)
        }
    }

    private func settingsSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(RouterTheme.inkSecondary)
                .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.horizontal, 14)
            .background(RouterTheme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.6))
        }
    }

    private func toggleRow(title: String, hint: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                Text(hint).font(.system(size: 11)).foregroundStyle(RouterTheme.inkSecondary)
            }
            Spacer()
            Toggle("", isOn: isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
        .padding(.vertical, 10)
    }

    private var hairlineDivider: some View {
        Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.5)
    }

    // MARK: - Uninstall

    private var uninstallButton: some View {
        Button(role: .destructive) {
            showUninstallAlert = true
        } label: {
            Text(String(localized: "settings.helper.uninstall.button"))
        }
        .buttonStyle(SettingsCompactButtonStyle(destructive: true))
        .disabled(routerService.helperStatus == .notInstalled)
        .alert(isPresented: $showUninstallAlert) {
            Alert(
                title: Text(String(localized: "settings.helper.uninstall.alert.title")),
                message: Text(String(localized: "settings.helper.uninstall.alert.message")),
                primaryButton: .default(Text(String(localized: "settings.helper.uninstall.alert.confirm"))) {
                    performUninstall()
                },
                secondaryButton: .default(Text(String(localized: "settings.helper.uninstall.alert.cancel")))
            )
        }
    }

    private func performUninstall() {
        if routerService.helperManager.activeMethod == .smAppService,
           routerService.helperManager.isBackgroundSwitchOff(),
           !routerService.helperManager.isPendingApproval {
            showBackgroundSwitchAlert = true
            return
        }
        Task {
            do {
                try await routerService.uninstallHelper()
            } catch {
                uninstallError = error.localizedDescription
                showUninstallErrorAlert = true
            }
        }
    }
}
