//
//  SplitDNSManagerSheet.swift
//  StaticRouteHelper
//
//  企业内网 Split DNS 管理弹窗：基于 macOS 原生 /etc/resolver/<domain>，不劫持全局 DNS，与 Clash / VPN 无感共存。
//

import SwiftUI

@available(macOS 14, *)
struct SplitDNSManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var routerService: RouterService
    @ObservedObject private var dnsManager = SplitDNSManager.shared
    @ObservedObject private var serviceManager = NetworkServiceManager.shared

    @State private var domainInput: String = ""
    @State private var nameserverInput: String = ""
    @State private var noteInput: String = ""

    private var canAdd: Bool {
        !dnsManager.isSyncing
            && !dnsManager.normalizeDomain(domainInput).isEmpty
            && !dnsManager.parseIPv4List(nameserverInput).isEmpty
    }

    private var onlineGateways: [(label: String, gw: String)] {
        serviceManager.profiles
            .filter { $0.isOnline && RouteValidator.isValidIPv4($0.routerGateway) }
            .map { ($0.primaryTitle, $0.routerGateway) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                SquircleIconBadge(systemName: "server.rack", tint: RouterTheme.indigo, secondaryTint: RouterTheme.opticalBlue, filled: true, size: 34, iconSize: 15)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("内网 DNS").font(.system(size: 15.5, weight: .bold)).foregroundStyle(RouterTheme.inkPrimary)
                    Text("指定域名走内网 DNS，不影响公网与代理").font(.system(size: 11)).foregroundStyle(RouterTheme.inkSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 12)

            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)

            VStack(alignment: .leading, spacing: 12) {
                addEntryCard
                entryListCard

                if let err = dnsManager.lastSyncError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(RouterTheme.danger)
                        Text(err).font(.system(size: 11.5)).foregroundStyle(RouterTheme.danger)
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RouterTheme.dangerSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)

            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)

            HStack {
                HStack(spacing: 5) {
                    Circle().fill(RouterTheme.success).frame(width: 6, height: 6)
                    Text("已生效 \(dnsManager.activeCount) 项").font(.system(size: 11, design: .monospaced)).foregroundStyle(RouterTheme.inkSecondary)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true))
            }
            .padding(.horizontal, 20).padding(.vertical, 11)
        }
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .background(ArchitecturalGridBackdrop())
    }

    private var addEntryCard: some View {
        GlassFormCard(kicker: "", title: "新增规则") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("域名后缀").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(RouterTheme.inkSecondary)
                        TextField("corp.internal", text: $domainInput)
                            .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                            .padding(.horizontal, 10).padding(.vertical, 6.5)
                            .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("DNS 服务器").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(RouterTheme.inkSecondary)
                            Spacer()
                            if let first = onlineGateways.first {
                                Button("填入 \(first.gw)") { nameserverInput = first.gw }
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(RouterTheme.skyInk)
                                    .buttonStyle(.plain)
                                    .help("填入 \(first.label) 网关 \(first.gw)")
                            }
                        }
                        TextField("20.70.8.1", text: $nameserverInput)
                            .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                            .padding(.horizontal, 10).padding(.vertical, 6.5)
                            .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                    }
                }

                HStack(spacing: 8) {
                    TextField("备注（可选）", text: $noteInput)
                        .textFieldStyle(.plain).font(.system(size: 11.5))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))

                    Button(dnsManager.isSyncing ? "同步中…" : "添加") {
                        Task {
                            await dnsManager.upsert(domain: domainInput, nameservers: nameserverInput, note: noteInput, routerService: routerService)
                            if dnsManager.lastSyncError == nil { domainInput = ""; nameserverInput = ""; noteInput = "" }
                        }
                    }
                    .buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true))
                    .disabled(!canAdd)
                    .fixedSize()
                }
            }
        }
    }

    private var entryListCard: some View {
        GlassFormCard(kicker: "", title: "已配置（\(dnsManager.entries.count)）") {
            if dnsManager.entries.isEmpty {
                Text("暂无内网 DNS 规则")
                    .font(.system(size: 11.5)).foregroundStyle(RouterTheme.inkTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(dnsManager.entries.enumerated()), id: \.element.id) { idx, entry in
                            HStack(spacing: 10) {
                                Circle().fill(entry.enabled ? RouterTheme.success : RouterTheme.inkTertiary.opacity(0.4)).frame(width: 6.5, height: 6.5)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text("*.\(entry.domain)").font(.system(size: 12.5, weight: .semibold, design: .monospaced)).foregroundStyle(RouterTheme.inkPrimary)
                                        if !entry.note.isEmpty {
                                            Text(entry.note).font(.system(size: 10.5)).foregroundStyle(RouterTheme.inkTertiary).lineLimit(1)
                                        }
                                    }
                                    Text(entry.nameservers.joined(separator: ", "))
                                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(RouterTheme.skyInk).lineLimit(1)
                                }
                                Spacer()
                                Button {
                                    Task { await dnsManager.remove(id: entry.id, routerService: routerService) }
                                } label: {
                                    Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(RouterTheme.danger)
                                        .padding(.horizontal, 7).padding(.vertical, 4)
                                        .liquidGlassCapsule(softTint: RouterTheme.danger, interactive: true)
                                }
                                .buttonStyle(.plain).disabled(dnsManager.isSyncing)

                                Toggle("", isOn: Binding(
                                    get: { entry.enabled },
                                    set: { _ in Task { await dnsManager.toggle(id: entry.id, routerService: routerService) } }
                                ))
                                .toggleStyle(.switch).labelsHidden().disabled(dnsManager.isSyncing)
                            }
                            .padding(.vertical, 8)

                            if idx < dnsManager.entries.count - 1 {
                                Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
                            }
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
        }
    }
}
