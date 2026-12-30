//
//  OutboundPickerSection.swift
//  StaticRouteHelper
//
//  Dinggao 表单卡 × Liquid Glass 控件：出口网卡业务选择与下一跳网关/代理配置。
//

import SwiftUI

enum ForwardRuleMode: String, CaseIterable, Identifiable {
    case route
    case proxy
    var id: String { rawValue }
    var label: String { self == .route ? "内核静态路由" : "代理隧道转发" }
}

extension GatewayType: Identifiable {
    var id: String { rawValue }
    var modeLabel: String { self == .ipAddress ? "网关 IP 地址" : "网卡接口直出 (-interface)" }
    var shortLabel: String { self == .ipAddress ? "网关 IP" : "网卡接口" }
}

@available(macOS 14, *)
struct OutboundPickerSection: View {
    static let customServiceTag = "__custom__"

    let mode: ForwardRuleMode
    @Binding var selectedService: String
    @Binding var gatewayType: GatewayType
    @Binding var gateway: String
    let gatewayError: String?
    @Binding var proxyHost: String
    @Binding var proxyPortText: String
    @Binding var proxyHTTP: Bool
    @Binding var proxyHTTPS: Bool
    @Binding var proxySOCKS: Bool
    let onServiceChanged: (NetworkServiceProfile?) -> Void

    @ObservedObject private var serviceManager = NetworkServiceManager.shared
    @State private var aliasEditingProfile: NetworkServiceProfile? = nil
    @State private var showServicePopover = false
    @State private var hoveredServiceTag: String? = nil

    private var currentProfile: NetworkServiceProfile? {
        serviceManager.profiles.first { $0.serviceName == selectedService }
    }

    private var currentServiceTitle: String {
        if let prof = currentProfile { return prof.pickerDescription }
        if selectedService == Self.customServiceTag { return "自定义网关 / 接口" }
        return selectedService.isEmpty ? "选择出口网卡" : selectedService
    }

    var body: some View {
        GlassFormCard(
            kicker: "OUTBOUND",
            title: "出口网卡与下一跳",
            footer: mode == .proxy ? "当分流目标包含 IPv4 或 CIDR 网段时，会自动拉起 utun 透明路由并绑定所选物理网卡出口。" : nil
        ) {
            HStack(spacing: 10) {
                Text("出口网卡业务").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                Spacer(minLength: 8)
                serviceGlassPicker
            }
            .padding(.vertical, 3)

            if let prof = currentProfile {
                rowDivider
                HStack(spacing: 8) {
                    Text("业务备注名").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                    Spacer()
                    Text(prof.customAlias.isEmpty ? "未设置（默认 \(prof.serviceName)）" : prof.customAlias)
                        .font(.system(size: 12)).foregroundStyle(RouterTheme.inkSecondary).lineLimit(1)
                    Button(prof.customAlias.isEmpty ? "设置…" : "修改…") { aliasEditingProfile = prof }
                        .buttonStyle(LiquidGlassButtonStyle(compact: true))
                }
                .padding(.vertical, 2)
            }

            if mode == .route {
                rowDivider
                HStack {
                    Text("下一跳类型").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                    Spacer()
                    SegmentedCapsulePicker(items: GatewayType.allCases, selection: $gatewayType, title: \.shortLabel).fixedSize()
                }
                .padding(.vertical, 3)
                .onChange(of: gatewayType) { _, newType in
                    guard let prof = currentProfile else { return }
                    if newType == .interface, !prof.bsdDevice.isEmpty { gateway = prof.bsdDevice }
                    else if newType == .ipAddress, !prof.routerGateway.isEmpty { gateway = prof.routerGateway }
                }

                rowDivider
                HStack(spacing: 8) {
                    Text(gatewayType == .ipAddress ? "下一跳网关 IP" : "网络接口名")
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                    Spacer()
                    TextField("", text: $gateway, prompt: Text(gatewayType == .ipAddress ? "如 172.20.10.1" : "如 en8 或 utun3"))
                        .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 9).padding(.vertical, 5).frame(width: 176)
                        .background(RouterTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                    if gatewayType == .ipAddress, let prof = currentProfile, !prof.routerGateway.isEmpty, gateway != prof.routerGateway {
                        Button("用默认网关") { gateway = prof.routerGateway }
                            .buttonStyle(LiquidGlassButtonStyle(compact: true))
                    }
                }
                .padding(.vertical, 2)

                if let err = gatewayError { Text(err).font(.caption).foregroundStyle(RouterTheme.danger).padding(.top, 4) }
            } else {
                rowDivider
                HStack(spacing: 6) {
                    Text("代理主机与端口").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                    Spacer()
                    TextField("", text: $proxyHost, prompt: Text("172.20.10.1"))
                        .textFieldStyle(.plain).multilineTextAlignment(.trailing).font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 9).padding(.vertical, 5).frame(width: 146)
                        .background(RouterTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                    Text(":").foregroundStyle(RouterTheme.inkTertiary)
                    TextField("", text: $proxyPortText, prompt: Text("1082"))
                        .textFieldStyle(.plain).multilineTextAlignment(.center).font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 6).padding(.vertical, 5).frame(width: 60)
                        .background(RouterTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                }
                .padding(.vertical, 2)

                rowDivider
                HStack(spacing: 8) {
                    Text("启用协议").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                    Spacer()
                    LiquidGlassGroup(spacing: 6) {
                        HStack(spacing: 6) {
                            protocolToggleChip("HTTP", isOn: $proxyHTTP)
                            protocolToggleChip("HTTPS", isOn: $proxyHTTPS)
                            protocolToggleChip("SOCKS5", isOn: $proxySOCKS)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .sheet(item: $aliasEditingProfile) { ServiceAliasEditSheet(profile: $0) }
    }

    private var rowDivider: some View {
        Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75).padding(.vertical, 8)
    }

    private var serviceGlassPicker: some View {
        Button { showServicePopover.toggle() } label: {
            HStack(spacing: 6) {
                Circle().fill(currentProfile?.isOnline == true ? RouterTheme.success : RouterTheme.inkTertiary).frame(width: 6, height: 6)
                Text(currentServiceTitle).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(RouterTheme.inkPrimary).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(RouterTheme.inkTertiary)
                    .rotationEffect(.degrees(showServicePopover ? 180 : 0)).animation(RouterTheme.fluidSpring, value: showServicePopover)
            }
            .padding(.horizontal, 11.5).padding(.vertical, 6).frame(maxWidth: 320, alignment: .trailing)
            .liquidGlassCapsule(interactive: true).contentShape(Capsule())
        }
        .buttonStyle(InteractiveCardButtonStyle(cornerRadius: 999))
        .popover(isPresented: $showServicePopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(serviceManager.profiles) { prof in
                    serviceOptionRow(tag: prof.serviceName, title: prof.pickerDescription, isOnline: prof.isOnline) {
                        selectedService = prof.serviceName
                        onServiceChanged(prof)
                    }
                }
                if mode == .route {
                    Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75).padding(.vertical, 3)
                    serviceOptionRow(tag: Self.customServiceTag, title: "自定义网关 / 接口（不绑定特定网卡）", isOnline: nil) {
                        selectedService = Self.customServiceTag
                        onServiceChanged(nil)
                    }
                }
            }
            .padding(7)
            .frame(minWidth: 290)
        }
    }

    private func serviceOptionRow(tag: String, title: String, isOnline: Bool?, onPick: @escaping () -> Void) -> some View {
        let isSelected = (selectedService == tag)
        let isHov = (hoveredServiceTag == tag)
        return Button {
            withAnimation(RouterTheme.fluidSpring) { onPick() }
            showServicePopover = false
        } label: {
            HStack(spacing: 8) {
                if let isOnline {
                    Circle().fill(isOnline ? RouterTheme.success : RouterTheme.inkTertiary.opacity(0.6)).frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? RouterTheme.skyInk : RouterTheme.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 12)
                if isSelected {
                    Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(RouterTheme.opticalBlue)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6.5)
            .background(isSelected ? RouterTheme.skySoft : (isHov ? RouterTheme.surface : .clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hoveredServiceTag = $0 ? tag : (hoveredServiceTag == tag ? nil : hoveredServiceTag) }
    }

    private func protocolToggleChip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button { withAnimation(RouterTheme.fluidSpring) { isOn.wrappedValue.toggle() } } label: {
            HStack(spacing: 4) {
                if isOn.wrappedValue { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
                Text(title).font(.system(size: 11, weight: isOn.wrappedValue ? .semibold : .medium, design: .monospaced))
            }
            .foregroundStyle(isOn.wrappedValue ? RouterTheme.skyInk : RouterTheme.inkSecondary)
            .padding(.horizontal, 9.5).padding(.vertical, 4.5)
            .liquidGlassCapsule(softTint: isOn.wrappedValue ? RouterTheme.opticalBlue : nil, interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 居中 Dinggao × Liquid Glass 网卡业务名称设置弹窗
@available(macOS 14, *)
struct ServiceAliasEditSheet: View {
    let profile: NetworkServiceProfile
    @Environment(\.dismiss) private var dismiss
    @State private var aliasInput: String

    init(profile: NetworkServiceProfile) {
        self.profile = profile; _aliasInput = State(initialValue: profile.customAlias)
    }

    var body: some View {
        ZStack {
            ArchitecturalGridBackdrop()
            VStack(alignment: .leading, spacing: 14) {
                GlassFormCard(kicker: "INTERFACE ALIAS", title: "设置网卡业务名称") {
                    HStack {
                        Text("系统硬件服务").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                        Spacer()
                        Text(profile.bsdDevice.isEmpty ? profile.serviceName : "\(profile.serviceName) (\(profile.bsdDevice))")
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(RouterTheme.inkSecondary)
                    }
                    .padding(.vertical, 2)
                    Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75).padding(.vertical, 8)
                    HStack(spacing: 10) {
                        Text("业务备注名").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                        TextField("", text: $aliasInput, prompt: Text("如：手机专网、办公内网（留空恢复默认）"))
                            .textFieldStyle(.plain).font(.system(size: 12.5))
                            .padding(.horizontal, 9).padding(.vertical, 5.5)
                            .background(RouterTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                            .onSubmit(saveAndClose)
                    }
                    .padding(.vertical, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(18)
        }
        .frame(width: 440, height: 205)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
                LiquidGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        if !profile.customAlias.isEmpty {
                            Button("恢复默认") { NetworkServiceManager.shared.setAlias("", for: profile.serviceName); dismiss() }
                                .buttonStyle(LiquidGlassButtonStyle(compact: true))
                        }
                        Spacer()
                        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(LiquidGlassButtonStyle(compact: true))
                        Button("保存") { saveAndClose() }.keyboardShortcut(.defaultAction).buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true))
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 11).background(RouterTheme.stageHeader)
            }
        }
    }

    private func saveAndClose() {
        NetworkServiceManager.shared.setAlias(aliasInput, for: profile.serviceName)
        dismiss()
    }
}
