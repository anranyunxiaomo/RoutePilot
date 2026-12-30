//
//  RouteCardRowView.swift
//  StaticRouteHelper
//
//  专业 macOS 紧致规则列表行：置于统一分组容器内，克制色彩层级与防缩放挤压操作栏。
//

import SwiftUI

@available(macOS 14, *)
struct RouteCardRowView: View {
    let rule: RouteRule
    let allRules: [RouteRule]
    let routerService: RouterService
    let isBatchOperating: Bool
    let onToggleAutoActivate: () -> Void
    let onEdit: () -> Void
    let onAssignGroups: () -> Void
    let onDelete: () -> Void
    var onInspectConnections: (() -> Void)? = nil
    let onError: (RouterError) -> Void

    @ObservedObject private var serviceManager = NetworkServiceManager.shared
    @ObservedObject private var healthInspector = RouteHealthInspector.shared
    @State private var isHovered = false

    private var gatewayHealth: GatewayHealthState {
        guard rule.isActive, rule.gatewayType == .ipAddress || rule.isProxyRule else { return .unknown }
        return healthInspector.health(forKey: rule.healthProbeKey)
    }

    private var isBoundServiceOffline: Bool {
        guard !rule.proxyService.isEmpty, let prof = serviceManager.profiles.first(where: { $0.serviceName == rule.proxyService }) else { return false }
        return !prof.isOnline
    }

    private var gatewayHealthTooltip: String {
        guard rule.isActive else { return "规则未激活" }
        switch gatewayHealth {
        case .reachable(let ms): return rule.isProxyRule ? "代理端口可达（\(ms) ms）" : "下一跳网关可达（\(ms) ms）"
        case .unreachable(let reason): return reason
        case .unknown: return "规则已激活"
        }
    }

    private var cardAccent: Color { rule.isProxyRule ? RouterTheme.teal : RouterTheme.accent }

    private var destinationTitle: String {
        if rule.isProxyRule {
            let list = rule.proxyTargetList
            if list.isEmpty || list.contains("0.0.0.0/0") { return "需补充定向目标" }
            return list.count == 1 ? list[0] : "\(list[0]) 等 \(list.count) 项"
        }
        return rule.cidrNotation
    }

    private var modeLabel: String {
        if rule.isProxyRule {
            if rule.isLegacyGlobalProxy { return "已下线·需补目标" }
            if rule.hasIPProxyTargets && rule.hasDomainProxyTargets { return "TUN + PAC" }
            return rule.hasIPProxyTargets ? "TUN 分流" : "PAC 分流"
        }
        return rule.gatewayType == .interface ? "接口路由" : "静态路由"
    }

    private var outboundServiceTitle: String {
        if !rule.proxyService.isEmpty {
            return serviceManager.displayLabel(forService: rule.proxyService)
        }
        if rule.gatewayType == .interface {
            return serviceManager.displayLabel(forService: "", bsdDeviceFallback: rule.gateway)
        }
        if let matched = serviceManager.profiles.first(where: { !$0.routerGateway.isEmpty && $0.routerGateway == rule.gateway }) {
            return matched.titleWithDevice
        }
        return "自定义网关"
    }

    private var nextHopSummary: String {
        if rule.isProxyRule {
            var protos: [String] = []
            if rule.proxyUsesHTTP || rule.proxyUsesHTTPS { protos.append("HTTP/S") }
            if rule.proxyUsesSOCKS { protos.append("SOCKS5") }
            return "\(rule.gateway):\(rule.proxyPort) · \(protos.joined(separator: "/"))"
        }
        return rule.gatewayType == .interface ? "接口直出 (\(rule.gateway))" : "下一跳 \(rule.gateway)"
    }

    var body: some View {
        HStack(spacing: 12) {
            // 左侧状态点与网关可达性健康指示
            let dotColor: Color = !rule.isActive
                ? RouterTheme.inkTertiary.opacity(0.35)
                : (gatewayHealth.isUnreachable ? RouterTheme.warning : RouterTheme.skyAccent)
            Circle()
                .fill(dotColor)
                .frame(width: 7.5, height: 7.5)
                .shadow(color: rule.isActive ? dotColor.opacity(0.45) : .clear, radius: 3)
                .help(gatewayHealthTooltip)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(destinationTitle).font(.system(size: 13.5, weight: .semibold, design: .monospaced)).foregroundStyle(RouterTheme.inkPrimary).lineLimit(1)
                    Text(modeLabel).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(rule.isLegacyGlobalProxy ? RouterTheme.inkTertiary : (rule.isProxyRule ? RouterTheme.teal : RouterTheme.skyInk))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(rule.isLegacyGlobalProxy ? RouterTheme.surface : (rule.isProxyRule ? RouterTheme.tealSoft : RouterTheme.skySoft), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .fixedSize()
                    if case .unreachable(let reason) = gatewayHealth {
                        HStack(spacing: 3) {
                            Image(systemName: "wifi.exclamationmark").font(.system(size: 9, weight: .bold))
                            Text(rule.isProxyRule ? "代理端口不可达" : "网关不可达").font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(RouterTheme.warning).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RouterTheme.warningSoft, in: RoundedRectangle(cornerRadius: 5, style: .continuous)).fixedSize().help(reason)
                    }
                    if let conflictHint = RouteConflictDetector.activeConflictSummary(for: rule, in: allRules) {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 8.5)); Text("网段重叠")
                        }
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(RouterTheme.warning)
                        .padding(.horizontal, 6).padding(.vertical, 2).background(RouterTheme.warningSoft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .fixedSize().help(conflictHint)
                    }
                    ForEach(rule.groups.prefix(2)) { g in
                        Text(g.name).font(.system(size: 10, weight: .medium)).foregroundStyle(RouterTheme.inkSecondary)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous)).fixedSize()
                    }
                }

                HStack(spacing: 5) {
                    Text(outboundServiceTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(RouterTheme.inkSecondary)
                        .lineLimit(1)

                    if isBoundServiceOffline {
                        Text("离线").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(RouterTheme.inkTertiary)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous)).fixedSize()
                    }
                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(RouterTheme.inkTertiary)
                    Text(nextHopSummary).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(RouterTheme.inkSecondary).lineLimit(1).truncationMode(.tail)
                    if rule.isActive && rule.isPureCIDRProxy { TunRateInlineLabel() }
                }
            }

            Spacer(minLength: 8)

            // OrbStack 极净操作区：平时仅常驻「自启轻图标 + 主开关」，悬停平滑淡入极简操作图标
            HStack(spacing: 4) {
                if isHovered {
                    HStack(spacing: 2) {
                        if rule.isActive && (!rule.isProxyRule || rule.isPureCIDRProxy), let onInspectConnections {
                            hoverIconButton(icon: "link", tint: RouterTheme.teal, help: "查看活跃内网连接", action: onInspectConnections)
                        }
                        hoverIconButton(icon: "folder", tint: RouterTheme.inkSecondary, help: "管理所属分组", action: onAssignGroups)
                        hoverIconButton(icon: "pencil", tint: RouterTheme.inkPrimary, help: "编辑规则", action: onEdit)
                        hoverIconButton(icon: "trash", tint: RouterTheme.danger, help: "删除规则", action: onDelete)
                    }
                    .transition(.opacity)
                }

                Button(action: onToggleAutoActivate) {
                    Image(systemName: rule.autoActivate ? "bolt.fill" : "bolt")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(rule.autoActivate ? RouterTheme.skyInk : RouterTheme.inkTertiary)
                        .frame(width: 26, height: 24)
                        .background(rule.autoActivate ? RouterTheme.skySoft : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(rule.autoActivate ? "已开启网口上线自启（点击关闭）" : "点击开启网口上线自启")

                RouteSwitchControl(
                    rule: rule,
                    allRules: allRules,
                    tintColor: cardAccent,
                    routerService: routerService,
                    onError: onError
                )
                .padding(.leading, 4)
                .disabled((!rule.isProxyRule && (routerService.helperStatus != .installed || routerService.isAutoReinstallInProgress)) || isBatchOperating || rule.isLegacyGlobalProxy)
            }
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9.5)
        .background(isHovered ? RouterTheme.surface.opacity(0.45) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovered in withAnimation(.easeOut(duration: 0.14)) { isHovered = hovered } }
        .onTapGesture(count: 2, perform: onEdit)
        .contextMenu {
            Button("编辑规则…", action: onEdit)
            if rule.isActive && (!rule.isProxyRule || rule.isPureCIDRProxy), let onInspectConnections {
                Button("查看内网连接…", action: onInspectConnections)
            }
            Button("测试连通性") {
                let target = rule.isProxyRule
                    ? (rule.proxyTargetList.first?.components(separatedBy: "/").first ?? rule.gateway)
                    : (RouteValidator.isValidIPv4(rule.gateway) ? rule.gateway : rule.network)
                NotificationCenter.default.post(name: .navigateToConnectivityDiag, object: target)
            }
            Button(rule.autoActivate ? "关闭自动激活" : "开启网卡上线自动激活", action: onToggleAutoActivate)
            Button("管理所属分组…", action: onAssignGroups)
            Button("复制规则摘要", action: copySummary)
            Divider()
            Button("删除规则", role: .destructive, action: onDelete)
        }
    }

    private func hoverIconButton(icon: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11.5, weight: .medium)).foregroundStyle(tint)
                .frame(width: 26, height: 24)
                .background(RouterTheme.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    private func copySummary() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(destinationTitle) | \(outboundServiceTitle) -> \(nextHopSummary)", forType: .string)
    }
}

/// 仅在已激活纯 CIDR 透明分流规则行按需挂载的轻量速率子视图，彻底隔离其余规则行免受速率刷新重绘
@available(macOS 14, *)
private struct TunRateInlineLabel: View {
    @ObservedObject private var sampler = InterfaceThroughputSampler.shared
    var body: some View {
        if let rate = sampler.ratesByInterface["utun\(ProxyTunnelCoordinator.baseDeviceUnit)"], rate.isActive {
            Text("· ↓\(InterfaceThroughputSampler.formatRate(rate.rxBps)) ↑\(InterfaceThroughputSampler.formatRate(rate.txBps))")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(RouterTheme.teal).lineLimit(1).fixedSize()
        }
    }
}

@available(macOS 14, *)
struct RouteSwitchControl: View {
    let rule: RouteRule
    var allRules: [RouteRule] = []
    var tintColor: Color = RouterTheme.accent
    let routerService: RouterService
    let onError: (RouterError) -> Void

    @State private var isLoading = false
    @State private var optimisticActive: Bool? = nil

    var body: some View {
        HStack(spacing: 6) {
            if isLoading { ProgressView().controlSize(.mini).scaleEffect(0.8) }
            Toggle("", isOn: Binding(
                get: { optimisticActive ?? rule.isActive },
                set: { newValue in
                    guard !isLoading else { return }
                    optimisticActive = newValue
                    Task { await toggle(to: newValue) }
                }
            ))
            .toggleStyle(.switch).controlSize(.small).tint(tintColor).labelsHidden()
            .disabled(isLoading)
        }
    }

    @MainActor
    private func toggle(to active: Bool) async {
        isLoading = true
        defer { isLoading = false; optimisticActive = nil }
        do {
            if active {
                try await routerService.activateRoute(rule, allRules: allRules)
                rule.isActive = true
            } else {
                try await routerService.deactivateRoute(rule, allRules: allRules)
                rule.isActive = false
            }
            RouteHealthInspector.shared.updateTrackedRules(allRules)
        } catch let error as RouterError {
            routerService.reconcileActiveState(for: rule); onError(error)
        } catch {
            routerService.reconcileActiveState(for: rule); onError(.xpcError(error.localizedDescription))
        }
    }
}
