//
//  RouteOverviewHeader.swift
//  StaticRouteHelper
//
//  Dinggao Precision Minimalism 网络接口概览矩阵：双层等宽微标 + 双态网卡卡片 + 全胶囊操作。
//

import SwiftUI

enum RuleListKindFilter: String, CaseIterable, Identifiable {
    case all, staticRoute, proxyAndTun

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部"
        case .staticRoute: return "静态路由"
        case .proxyAndTun: return "代理分流"
        }
    }
}

@available(macOS 14, *)
struct NetworkServicesDeckView: View {
    @Binding var serviceFilter: String?
    let onAddRuleForService: (String) -> Void

    @EnvironmentObject private var routerService: RouterService
    @ObservedObject private var serviceManager = NetworkServiceManager.shared
    @ObservedObject private var sampler = InterfaceThroughputSampler.shared
    @State private var editingAliasProfile: NetworkServiceProfile? = nil
    @State private var showDualSplitWizard = false
    @State private var showOfflineHardware = false
    @State private var promotingService: String? = nil
    @State private var promoteError: String? = nil

    private var onlineProfiles: [NetworkServiceProfile] { serviceManager.profiles.filter(\.isOnline) }
    private var offlineProfiles: [NetworkServiceProfile] { serviceManager.profiles.filter { !$0.isOnline } }
    private let gridColumns = [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text("本机网卡")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(RouterTheme.inkSecondary)
                Text("\(onlineProfiles.count) 在线")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(RouterTheme.skyInk)
                    .padding(.horizontal, 6.5).padding(.vertical, 2)
                    .background(RouterTheme.skySoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                if let activeFilter = serviceFilter {
                    Button { withAnimation(RouterTheme.fluidSpring) { serviceFilter = nil } } label: {
                        HStack(spacing: 4) { Text("筛选: \(serviceManager.displayLabel(forService: activeFilter))"); Image(systemName: "xmark.circle.fill") }
                            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(RouterTheme.skyInk)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(RouterTheme.skySoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 8)

                if onlineProfiles.count >= 2 {
                    Button { showDualSplitWizard = true } label: {
                        Label("双网向导", systemImage: "arrow.triangle.branch")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(RouterTheme.skyInk)
                            .padding(.horizontal, 8).padding(.vertical, 3.5)
                            .background(RouterTheme.skySoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                if !offlineProfiles.isEmpty {
                    Button { withAnimation(RouterTheme.fluidSpring) { showOfflineHardware.toggle() } } label: {
                        HStack(spacing: 3.5) {
                            Text(showOfflineHardware ? "收起离线" : "离线 (\(offlineProfiles.count))")
                            Image(systemName: showOfflineHardware ? "chevron.up" : "chevron.down").font(.system(size: 8.5, weight: .bold))
                        }
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(RouterTheme.inkSecondary)
                        .padding(.horizontal, 8).padding(.vertical, 3.5)
                        .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            if onlineProfiles.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "wifi.slash").font(.system(size: 14)).foregroundStyle(RouterTheme.warning)
                    Text("当前未检测到分配了 IPv4 地址的活跃网卡").font(.callout).foregroundStyle(RouterTheme.inkSecondary)
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.8))
            } else {
                serviceGrid(for: onlineProfiles)
            }

            if showOfflineHardware && !offlineProfiles.isEmpty {
                serviceGrid(for: offlineProfiles)
            }
        }
        .onAppear { sampler.retainSampling() }
        .onDisappear { sampler.releaseSampling() }
        .sheet(item: $editingAliasProfile) { ServiceAliasEditSheet(profile: $0) }
        .sheet(isPresented: $showDualSplitWizard) { DualNetworkSplitWizardSheet() }
        .alert("切换主出口失败", isPresented: Binding(get: { promoteError != nil }, set: { if !$0 { promoteError = nil } })) {
            Button("确定", role: .cancel) { promoteError = nil }
        } message: { Text(promoteError ?? "") }
    }

    private func serviceGrid(for profiles: [NetworkServiceProfile]) -> some View {
        LazyVGrid(columns: gridColumns, spacing: 8) {
            ForEach(profiles) { prof in
                NetworkServiceCardItem(
                    profile: prof,
                    rate: prof.bsdDevice.isEmpty ? nil : sampler.ratesByInterface[prof.bsdDevice],
                    isSelected: serviceFilter == prof.serviceName,
                    isPromoting: promotingService == prof.serviceName,
                    onToggleFilter: {
                        withAnimation(RouterTheme.fluidSpring) {
                            serviceFilter = (serviceFilter == prof.serviceName) ? nil : prof.serviceName
                        }
                    },
                    onPromotePrimary: {
                        Task {
                            promotingService = prof.serviceName
                            defer { promotingService = nil }
                            do { try await routerService.promotePrimaryNetworkService(prof.serviceName) }
                            catch { promoteError = error.localizedDescription }
                        }
                    },
                    onAddRule: { onAddRuleForService(prof.serviceName) },
                    onEditAlias: { editingAliasProfile = prof }
                )
            }
        }
    }
}

/// Dinggao 双态网卡卡片：未选中 #F5F5F7，选中 #FFFFFF + #38BDF8 光学细环，下层精致全胶囊按钮
@available(macOS 14, *)
private struct NetworkServiceCardItem: View {
    let profile: NetworkServiceProfile
    let rate: InterfaceRate?
    let isSelected: Bool
    let isPromoting: Bool
    let onToggleFilter: () -> Void
    let onPromotePrimary: () -> Void
    let onAddRule: () -> Void
    let onEditAlias: () -> Void

    @State private var isHovered = false

    private var iconSpec: (name: String, tint: Color) {
        let lower = profile.serviceName.lowercased()
        if lower.contains("iphone") || lower.contains("ipad") { return ("iphone", RouterTheme.teal) }
        if lower.contains("wi-fi") || lower.contains("wifi") { return ("wifi", RouterTheme.skyInk) }
        return ("cable.connector.horizontal", RouterTheme.indigo)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 9) {
            Image(systemName: iconSpec.name)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(profile.isOnline ? (isSelected ? RouterTheme.skyInk : iconSpec.tint) : RouterTheme.inkTertiary)
                .frame(width: 26, height: 26)
                .background(profile.isOnline ? (isSelected ? RouterTheme.skySoft : RouterTheme.surface) : RouterTheme.surface.opacity(0.5), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Circle().fill(profile.isOnline ? RouterTheme.success : RouterTheme.inkTertiary.opacity(0.4)).frame(width: 5.5, height: 5.5)
                    Text(profile.primaryTitle).font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(profile.isOnline ? RouterTheme.inkPrimary : RouterTheme.inkSecondary).lineLimit(1)
                    if !profile.bsdDevice.isEmpty {
                        Text(profile.bsdDevice).font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(RouterTheme.inkTertiary).fixedSize()
                    }
                }
                Text(telemetrySubtitle).font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(RouterTheme.inkSecondary).lineLimit(1).truncationMode(.middle)
            }

            Spacer(minLength: 4)

            if isHovered {
                HStack(spacing: 3) {
                    if profile.isOnline && !profile.isPrimaryDefault {
                        iconAction(icon: isPromoting ? "hourglass" : "arrow.up.to.line", tint: RouterTheme.inkPrimary, help: "设为默认主出口", disabled: isPromoting, action: onPromotePrimary)
                    }
                    iconAction(icon: "pencil", tint: RouterTheme.inkSecondary, help: "编辑网卡备注", action: onEditAlias)
                    iconAction(icon: "plus", tint: RouterTheme.skyInk, help: "为此网卡新增规则", action: onAddRule)
                }
                .transition(.opacity)
            } else if profile.isOnline && profile.isPrimaryDefault {
                Text("主出口")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(RouterTheme.opticalBlue, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 8.5)
        .frame(minHeight: 46)
        .modernCardSurface(cornerRadius: 10, isActive: isSelected, isHovered: isHovered, activeColor: RouterTheme.opticalBlue)
        .contentShape(shape)
        .onTapGesture(perform: onToggleFilter)
        .onHover { hovered in withAnimation(.easeOut(duration: 0.14)) { isHovered = hovered } }
        .contextMenu {
            if profile.isOnline && !profile.isPrimaryDefault {
                Button("设为默认主出口", action: onPromotePrimary).disabled(isPromoting)
            }
            Button("为此网卡新增规则…", action: onAddRule)
            Button(profile.customAlias.isEmpty ? "添加备注名…" : "修改备注名…", action: onEditAlias)
            Button(isSelected ? "取消按此网卡筛选" : "仅看此网卡规则", action: onToggleFilter)
        }
    }

    private func iconAction(icon: String, tint: Color, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(disabled).help(help)
    }

    private var telemetrySubtitle: String {
        if !profile.isOnline {
            return profile.customAlias.isEmpty ? "硬件未连接" : "\(profile.serviceName) · 未连接"
        }
        let ip = profile.ipv4Address.isEmpty ? "—" : profile.ipv4Address
        let gw = profile.routerGateway.isEmpty ? "直连" : profile.routerGateway
        if let rate, rate.isActive {
            return "\(ip) · ↓\(InterfaceThroughputSampler.formatRate(rate.rxBps)) ↑\(InterfaceThroughputSampler.formatRate(rate.txBps))"
        }
        return "\(ip) · 网关 \(gw)"
    }
}
