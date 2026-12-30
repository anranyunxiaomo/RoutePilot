//
//  GroupAutoTriggerSheet.swift
//  StaticRouteHelper
//
//  场景化网络环境自动触发配置弹窗：为路由分组绑定网卡上线与可选网段前缀条件，实现无感自动切换。
//

import SwiftData
import SwiftUI

@available(macOS 14, *)
struct GroupAutoTriggerSheet: View {
    let group: RouteGroup
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var routerService: RouterService
    @ObservedObject private var serviceManager = NetworkServiceManager.shared

    @State private var enabled: Bool = false
    @State private var selectedService: String = ""
    @State private var subnetPrefix: String = ""
    @State private var exclusiveActivate: Bool = false
    @State private var deactivateOnDisconnect: Bool = true
    @State private var isSaving: Bool = false

    private var selectedProfile: NetworkServiceProfile? {
        serviceManager.profiles.first { $0.serviceName == selectedService }
    }

    private var canSave: Bool {
        !isSaving && (!enabled || !selectedService.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                SquircleIconBadge(systemName: "bolt.badge.automatic", tint: RouterTheme.opticalBlue, secondaryTint: RouterTheme.indigo, filled: true, size: 34, iconSize: 15)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("自动触发 · \(group.name)").font(.system(size: 15.5, weight: .bold)).foregroundStyle(RouterTheme.inkPrimary)
                    Text("绑定网卡接入时自动启停本分组").font(.system(size: 11)).foregroundStyle(RouterTheme.inkSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 12)

            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)

            VStack(alignment: .leading, spacing: 12) {
                GlassFormCard(kicker: "", title: "触发条件") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("启用自动触发").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                            Spacer()
                            Toggle("", isOn: $enabled).toggleStyle(.switch).labelsHidden()
                        }

                        if enabled {
                            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("监听网卡").font(.system(size: 11, weight: .semibold)).foregroundStyle(RouterTheme.inkSecondary)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 7)], spacing: 7) {
                                    ForEach(serviceManager.profiles) { prof in
                                        let picked = (selectedService == prof.serviceName)
                                        Button {
                                            withAnimation(RouterTheme.fluidSpring) { selectedService = prof.serviceName }
                                        } label: {
                                            HStack(spacing: 6) {
                                                Circle().fill(prof.isOnline ? RouterTheme.skyAccent : RouterTheme.inkTertiary.opacity(0.35)).frame(width: 6, height: 6)
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(prof.primaryTitle).font(.system(size: 11.5, weight: picked ? .semibold : .medium))
                                                        .foregroundStyle(picked ? RouterTheme.skyInk : RouterTheme.inkPrimary).lineLimit(1)
                                                    Text(prof.isOnline ? "\(prof.bsdDevice) · \(prof.ipv4Address)" : "\(prof.bsdDevice) · 未连接")
                                                        .font(.system(size: 9.5, design: .monospaced)).foregroundStyle(RouterTheme.inkTertiary).lineLimit(1)
                                                }
                                                Spacer(minLength: 0)
                                                if picked { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(RouterTheme.opticalBlue) }
                                            }
                                            .padding(.horizontal, 9).padding(.vertical, 6.5)
                                            .background(picked ? RouterTheme.skySoft.opacity(0.85) : RouterTheme.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(picked ? RouterTheme.opticalBlue.opacity(0.5) : RouterTheme.hairlineBorder, lineWidth: 0.75))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)

                            HStack(spacing: 8) {
                                Text("IP 前缀（可选）").font(.system(size: 11.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                                Spacer()
                                TextField("20.70.", text: $subnetPrefix)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .frame(width: 110)
                                    .padding(.horizontal, 9).padding(.vertical, 5.5)
                                    .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))

                                if let ip = selectedProfile?.ipv4Address, !ip.isEmpty {
                                    let parts = ip.split(separator: ".")
                                    if parts.count == 4 {
                                        let suggested = "\(parts[0]).\(parts[1])."
                                        Button("填入 \(suggested)") { subnetPrefix = suggested }
                                            .buttonStyle(LiquidGlassButtonStyle(compact: true))
                                            .fixedSize()
                                    }
                                }
                            }
                        }
                    }
                }

                if enabled {
                    GlassFormCard(kicker: "", title: "策略") {
                        VStack(spacing: 8) {
                            HStack {
                                Text("拔线或离开时自动停用").font(.system(size: 12, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                                Spacer()
                                Toggle("", isOn: $deactivateOnDisconnect).toggleStyle(.switch).labelsHidden()
                            }
                            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
                            HStack {
                                Text("独占激活（停用其他分组）").font(.system(size: 12, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                                Spacer()
                                Toggle("", isOn: $exclusiveActivate).toggleStyle(.switch).labelsHidden()
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)

            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)

            LiquidGlassGroup(spacing: 8) {
                HStack {
                    Spacer()
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(LiquidGlassButtonStyle(compact: true)).disabled(isSaving)
                    Button(isSaving ? "保存中…" : "保存") { Task { await saveAndEvaluate() } }
                        .keyboardShortcut(.defaultAction).buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true)).disabled(!canSave)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 11)
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .background(ArchitecturalGridBackdrop())
        .animation(RouterTheme.fluidSpring, value: enabled)
        .onAppear {
            enabled = group.hasAutoTrigger
            selectedService = group.autoTriggerService.isEmpty ? (serviceManager.profiles.first(where: \.isOnline)?.serviceName ?? "") : group.autoTriggerService
            subnetPrefix = group.autoTriggerSubnetPrefix
            exclusiveActivate = group.autoExclusiveActivate
            deactivateOnDisconnect = group.autoDeactivateOnDisconnect
        }
    }

    @MainActor
    private func saveAndEvaluate() async {
        isSaving = true
        defer { isSaving = false }
        group.autoTriggerService = enabled ? selectedService : ""
        group.autoTriggerSubnetPrefix = enabled ? subnetPrefix.trimmingCharacters(in: .whitespaces) : ""
        group.autoExclusiveActivate = exclusiveActivate
        group.autoDeactivateOnDisconnect = deactivateOnDisconnect
        modelContext.saveOrLog(operation: "GroupAutoTriggerSheet.save")
        if enabled {
            await RouteAutoProfileEngine.shared.evaluateAndApply(context: modelContext, routerService: routerService, reason: "manualSave", force: true)
        }
        dismiss()
    }
}
