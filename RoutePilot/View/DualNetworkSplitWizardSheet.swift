//
//  DualNetworkSplitWizardSheet.swift
//  StaticRouteHelper
//
//  双网卡「一键内外网分流向导」：自动识别外网主出口与内网专线网卡，一键置顶主出口并批量生成激活内网静态路由。
//

import SwiftData
import SwiftUI

@available(macOS 14, *)
struct DualNetworkSplitWizardSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var routerService: RouterService
    @ObservedObject private var serviceManager = NetworkServiceManager.shared
    @Query(sort: \RouteRule.createdAt) private var existingRules: [RouteRule]

    @State private var externalService: String = ""
    @State private var internalService: String = ""
    @State private var selectedCIDRs: Set<String> = []
    @State private var customCIDRInput: String = ""
    @State private var promoteExternal: Bool = true
    @State private var enableAutoRestore: Bool = true
    @State private var isApplying: Bool = false
    @State private var errorMessage: String? = nil

    private var onlineProfiles: [NetworkServiceProfile] { serviceManager.profiles.filter(\.isOnline) }
    private var internalProfile: NetworkServiceProfile? { onlineProfiles.first { $0.serviceName == internalService } }
    private var externalProfile: NetworkServiceProfile? { onlineProfiles.first { $0.serviceName == externalService } }

    /// 根据所选内网网卡 IPv4 自动推断推荐网段 + 常用企业私有网段
    private var recommendedCIDRs: [String] {
        var list: [String] = []
        if let ip = internalProfile?.ipv4Address, RouteValidator.isValidIPv4(ip) {
            let parts = ip.split(separator: ".")
            if parts.count == 4 {
                list.append("\(parts[0]).0.0.0/8")
                list.append("\(parts[0]).\(parts[1]).0.0/16")
            }
        }
        for preset in ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"] where !list.contains(preset) {
            list.append(preset)
        }
        return list
    }

    private var canApply: Bool {
        !isApplying && !externalService.isEmpty && !internalService.isEmpty
            && externalService != internalService && !finalCIDRs.isEmpty
    }

    private var finalCIDRs: [String] {
        var list = Array(selectedCIDRs)
        let extra = customCIDRInput.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { IPv4CIDRUtils.parseCIDR($0) != nil }
        for c in extra where !list.contains(c) { list.append(c) }
        return list.sorted()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                SquircleIconBadge(systemName: "arrow.triangle.branch", tint: RouterTheme.opticalBlue, secondaryTint: RouterTheme.teal, filled: true, size: 34, iconSize: 15)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("双网分流向导").font(.system(size: 15.5, weight: .bold)).foregroundStyle(RouterTheme.inkPrimary)
                    Text("外网走主出口，内网段走专线").font(.system(size: 11)).foregroundStyle(RouterTheme.inkSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 12)

            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)

            VStack(alignment: .leading, spacing: 12) {
                roleSelectionCard
                cidrSelectionCard
                optionsCard
                if let errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(RouterTheme.danger)
                        Text(errorMessage).font(.system(size: 11.5)).foregroundStyle(RouterTheme.danger)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RouterTheme.dangerSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)

            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 10) {
                    Text("将生效 \(finalCIDRs.count) 条内网路由").font(.system(size: 11, design: .monospaced)).foregroundStyle(RouterTheme.inkSecondary)
                    Spacer()
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(LiquidGlassButtonStyle(compact: true)).disabled(isApplying)
                    Button(isApplying ? "应用中…" : "一键生效") { Task { await applySplitSetup() } }
                        .keyboardShortcut(.defaultAction).buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true)).disabled(!canApply)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 11)
        }
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
        .background(ArchitecturalGridBackdrop())
        .onAppear { autoSelectDefaults() }
        .onChange(of: internalService) { _, _ in preselectInferredCIDR() }
    }

    private var roleSelectionCard: some View {
        GlassFormCard(kicker: "", title: "选择网卡") {
            HStack(spacing: 10) {
                rolePickerColumn(title: "外网主出口", icon: "globe", tint: RouterTheme.opticalBlue, selection: $externalService, excluded: internalService)
                Button {
                    withAnimation(RouterTheme.fluidSpring) { swap(&externalService, &internalService) }
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(RouterTheme.skyInk)
                        .frame(width: 28, height: 28)
                        .liquidGlassCapsule(softTint: RouterTheme.opticalBlue, interactive: true)
                }
                .buttonStyle(.plain)
                .help("互换外网与内网网卡")
                rolePickerColumn(title: "内网专线", icon: "building.2", tint: RouterTheme.indigo, selection: $internalService, excluded: externalService)
            }
        }
    }

    private func rolePickerColumn(title: String, icon: String, tint: Color, selection: Binding<String>, excluded: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(tint)
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(RouterTheme.inkSecondary)
            }
            VStack(spacing: 5) {
                ForEach(onlineProfiles) { prof in
                    let picked = (selection.wrappedValue == prof.serviceName)
                    let disabled = (prof.serviceName == excluded)
                    Button {
                        withAnimation(RouterTheme.fluidSpring) { selection.wrappedValue = prof.serviceName }
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(picked ? tint : RouterTheme.inkTertiary.opacity(0.35)).frame(width: 6, height: 6)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(prof.primaryTitle).font(.system(size: 11.5, weight: picked ? .semibold : .medium))
                                    .foregroundStyle(picked ? RouterTheme.skyInk : RouterTheme.inkPrimary).lineLimit(1)
                                Text("\(prof.bsdDevice) · \(prof.ipv4Address)").font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(RouterTheme.inkTertiary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 6.5)
                        .background(picked ? RouterTheme.skySoft.opacity(0.8) : RouterTheme.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(picked ? tint.opacity(0.5) : RouterTheme.hairlineBorder, lineWidth: 0.75))
                        .opacity(disabled ? 0.42 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cidrSelectionCard: some View {
        GlassFormCard(kicker: "", title: "内网网段") {
            VStack(alignment: .leading, spacing: 8) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 7)], spacing: 7) {
                    ForEach(recommendedCIDRs, id: \.self) { cidr in
                        let on = selectedCIDRs.contains(cidr)
                        Button {
                            withAnimation(RouterTheme.fluidSpring) {
                                if on { selectedCIDRs.remove(cidr) } else { selectedCIDRs.insert(cidr) }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 11)).foregroundStyle(on ? RouterTheme.opticalBlue : RouterTheme.inkTertiary)
                                Text(cidr).font(.system(size: 11, weight: on ? .semibold : .medium, design: .monospaced))
                                    .foregroundStyle(on ? RouterTheme.skyInk : RouterTheme.inkPrimary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(on ? RouterTheme.skySoft : RouterTheme.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(on ? RouterTheme.opticalBlue.opacity(0.45) : RouterTheme.hairlineBorder, lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 8) {
                    Text("自定义").font(.system(size: 11.5)).foregroundStyle(RouterTheme.inkSecondary)
                    TextField("192.168.50.0/24（逗号分隔）", text: $customCIDRInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                }
            }
        }
    }

    private var optionsCard: some View {
        GlassFormCard(kicker: "", title: "选项") {
            VStack(spacing: 8) {
                HStack {
                    Text("将「\(externalProfile?.primaryTitle ?? "外网网卡")」设为主出口")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                    Spacer()
                    Toggle("", isOn: $promoteExternal).toggleStyle(.switch).labelsHidden()
                }
                Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
                HStack {
                    Text("开机或重连后自动恢复")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                    Spacer()
                    Toggle("", isOn: $enableAutoRestore).toggleStyle(.switch).labelsHidden()
                }
            }
        }
    }

    private func autoSelectDefaults() {
        guard onlineProfiles.count >= 2 else { return }
        let ext = onlineProfiles.first { $0.serviceName.lowercased().contains("wi-fi") || $0.serviceName.lowercased().contains("iphone") } ?? onlineProfiles[0]
        let intr = onlineProfiles.first { $0.serviceName != ext.serviceName } ?? onlineProfiles[1]
        externalService = ext.serviceName
        internalService = intr.serviceName
        preselectInferredCIDR()
    }

    private func preselectInferredCIDR() {
        selectedCIDRs.removeAll()
        if let first = recommendedCIDRs.first { selectedCIDRs.insert(first) }
    }

    @MainActor
    private func applySplitSetup() async {
        guard let intr = internalProfile else { return }
        isApplying = true
        errorMessage = nil
        defer { isApplying = false }

        do {
            if promoteExternal, !externalService.isEmpty {
                try await routerService.promotePrimaryNetworkService(externalService)
            }
            let useGatewayIP = RouteValidator.isValidIPv4(intr.routerGateway)
            let gwValue = useGatewayIP ? intr.routerGateway : intr.bsdDevice
            let gwType: GatewayType = useGatewayIP ? .ipAddress : .interface
            guard !gwValue.isEmpty else {
                errorMessage = "所选内网网卡未检测到有效网关或 BSD 接口名。"
                return
            }

            var toActivate: [RouteRule] = []
            for cidr in finalCIDRs {
                guard let parsed = IPv4CIDRUtils.parseCIDR(cidr) else { continue }
                if let existing = existingRules.first(where: { !$0.isProxyRule && $0.network == parsed.network && $0.prefixLength == parsed.prefixLength }) {
                    existing.gateway = gwValue; existing.gatewayType = gwType
                    existing.proxyService = intr.serviceName; existing.autoActivate = enableAutoRestore
                    toActivate.append(existing)
                } else {
                    let rule = RouteRule(network: parsed.network, prefixLength: parsed.prefixLength, gatewayType: gwType, gateway: gwValue, autoActivate: enableAutoRestore, proxyService: intr.serviceName)
                    modelContext.insert(rule); toActivate.append(rule)
                }
            }
            modelContext.saveOrLog(operation: "DualNetworkSplitWizardSheet.apply")
            let latestAll = (try? modelContext.fetch(FetchDescriptor<RouteRule>())) ?? existingRules
            let result = await routerService.activateRoutes(toActivate, allRules: latestAll)
            modelContext.saveOrLog(operation: "DualNetworkSplitWizardSheet.activate")
            if result.hasFailures {
                errorMessage = result.failures.map { "\($0.rule.cidrNotation): \($0.error)" }.joined(separator: "\n")
                return
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
