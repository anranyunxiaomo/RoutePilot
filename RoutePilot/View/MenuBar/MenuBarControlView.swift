//
//  MenuBarControlView.swift
//  StaticRouteHelper
//
//  macOS 顶部菜单栏常驻控制中心：实时吞吐/异常速览、在线网卡状态、分组与规则一键启停及主窗口唤起。
//

import AppKit
import SwiftData
import SwiftUI

extension Notification.Name {
    static let navigateToConnectivityDiag = Notification.Name("com.anran.routepilot.navigateToConnectivityDiag")
    static let menuBarVisibilityDidChange = Notification.Name("com.anran.routepilot.menuBarVisibilityDidChange")
}

/// 轻量菜单栏常驻图标（零后台轮询，杜绝无意义 CPU 唤醒）
@available(macOS 14, *)
struct MenuBarStatusLabel: View {
    var body: some View {
        Image(systemName: "network")
    }
}

/// 菜单栏弹出控制面板
@available(macOS 14, *)
struct MenuBarControlView: View {
    @EnvironmentObject private var routerService: RouterService
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var serviceManager = NetworkServiceManager.shared

    @Query(sort: \RouteGroup.sortOrder) private var groups: [RouteGroup]
    @Query(sort: \RouteRule.createdAt) private var allRules: [RouteRule]

    @State private var busyID: UUID? = nil

    private var activeCount: Int { allRules.filter(\.isActive).count }
    private var onlineServices: [NetworkServiceProfile] { serviceManager.profiles.filter(\.isOnline) }
    private var primaryOutletTitle: String {
        onlineServices.first(where: \.isPrimaryDefault)?.primaryTitle ?? onlineServices.first?.primaryTitle ?? "未检测到主出口"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerSummary
            Divider()
            onlineInterfacesStrip
            Divider()
            quickGroupsAndRules
            Divider()
            footerActions
        }
        .padding(12)
        .frame(width: 320)
        .onAppear { serviceManager.refresh() }
    }

    // MARK: - 顶部速率与异常概览

    private var headerSummary: some View {
        ZStack {
            HStack {
                Circle().fill(RouterTheme.opticalBlue.opacity(0.18)).frame(width: 56, height: 56).blur(radius: 16)
                Spacer()
                Circle().fill(RouterTheme.teal.opacity(0.16)).frame(width: 44, height: 44).blur(radius: 14)
            }
            .padding(.horizontal, 8)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle().fill(RouterTheme.opticalBlue).frame(width: 6, height: 6)
                        Text("静态路由助手")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(RouterTheme.inkPrimary)
                        Text("\(activeCount)/\(allRules.count) 生效")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(activeCount > 0 ? RouterTheme.skyInk : RouterTheme.inkSecondary)
                            .padding(.horizontal, 6.5).padding(.vertical, 1.5)
                            .background(activeCount > 0 ? RouterTheme.skySoft : RouterTheme.surface, in: Capsule())
                    }
                    HStack(spacing: 6) {
                        Text("主出口：\(primaryOutletTitle)")
                            .foregroundStyle(RouterTheme.inkSecondary)
                            .lineLimit(1)
                    }
                    .font(.system(size: 11, weight: .medium))
                }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .liquidGlassSurface(cornerRadius: 15, clear: true, interactive: false)
    }

    // MARK: - 在线网卡一览

    private var onlineInterfacesStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("在线网卡 (\(onlineServices.count))")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            if onlineServices.isEmpty {
                Text("未检测到已分配 IPv4 的活跃网卡")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(onlineServices.prefix(3)) { prof in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(RouterTheme.success)
                            .frame(width: 6, height: 6)
                        Text(prof.primaryTitle)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                        if !prof.bsdDevice.isEmpty {
                            Text(prof.bsdDevice)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(prof.ipv4Address)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - 分组与规则快捷开关

    private var quickGroupsAndRules: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !groups.isEmpty {
                Text("分组快捷切换")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(groups.prefix(4)) { group in
                    let groupActive = !group.routes.isEmpty && group.routes.allSatisfy(\.isActive)
                    HStack(spacing: 6) {
                        Image(systemName: group.iconName ?? "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(RouterTheme.indigo)
                        Text(group.name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Text("\(group.routes.filter(\.isActive).count)/\(group.routes.count)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(groupActive ? "停用组" : "激活组") {
                            Task { await toggleGroup(group, activate: !groupActive) }
                        }
                        .buttonStyle(LiquidGlassButtonStyle(prominent: !groupActive, compact: true))
                        .disabled(group.routes.isEmpty || busyID != nil)
                    }
                }
            }

            if !allRules.isEmpty {
                Text("常用规则")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, groups.isEmpty ? 0 : 2)
                ForEach(allRules.prefix(5)) { rule in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(rule.isActive ? (rule.isProxyRule ? RouterTheme.teal : RouterTheme.accent) : Color.secondary.opacity(0.35))
                            .frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(rule.isProxyRule ? (rule.proxyTargetList.first ?? "需补充目标") : rule.cidrNotation)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                            Text(rule.isProxyRule ? "\(rule.gateway):\(rule.proxyPort)" : "网关 \(rule.gateway)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { rule.isActive },
                            set: { next in Task { await toggleRule(rule, activate: next) } }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                        .disabled(busyID != nil || rule.isLegacyGlobalProxy)
                    }
                }
            }
        }
    }

    // MARK: - 底部操作栏

    private var footerActions: some View {
        LiquidGlassGroup(spacing: 7) {
            HStack(spacing: 7) {
                ExplicitActionChip(title: "打开主界面", icon: "macwindow", style: .prominent, compact: true) { openMainWindow() }
                ExplicitActionChip(title: "诊断", icon: "stethoscope", style: .neutral, compact: true) { openMainAndPost(.navigateToConnectivityDiag) }
                Spacer()
                Button("退出") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(RouterTheme.inkSecondary)
            }
        }
    }

    // MARK: - Actions

    @MainActor
    private func toggleGroup(_ group: RouteGroup, activate: Bool) async {
        busyID = group.id; defer { busyID = nil }
        _ = activate ? await routerService.activateRoutes(group.routes, allRules: allRules) : await routerService.deactivateRoutes(group.routes, allRules: allRules)
        modelContext.saveOrLog(operation: "MenuBar.toggleGroup")
    }

    @MainActor
    private func toggleRule(_ rule: RouteRule, activate: Bool) async {
        busyID = rule.id; defer { busyID = nil }
        do {
            if activate { try await routerService.activateRoute(rule, allRules: allRules); rule.isActive = true }
            else { try await routerService.deactivateRoute(rule, allRules: allRules); rule.isActive = false }
            modelContext.saveOrLog(operation: "MenuBar.toggleRule")
        } catch { routerService.reconcileActiveState(for: rule) }
    }

    private func openMainWindow() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let win = NSApplication.shared.windows.first(where: { $0.canBecomeMain && !$0.title.isEmpty }) { win.makeKeyAndOrderFront(nil) }
        else { openWindow(id: "main") }
    }

    private func openMainAndPost(_ name: Notification.Name) {
        openMainWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { NotificationCenter.default.post(name: name, object: nil) }
    }
}
