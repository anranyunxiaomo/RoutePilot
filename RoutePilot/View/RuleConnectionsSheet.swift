//
//  RuleConnectionsSheet.swift
//  StaticRouteHelper
//
//  单条定向内网规则的按需活跃连接透视居中弹窗：仅扫描命中该规则 CIDR 的进程与五元组，关窗即停，零后台空转。
//

import AppKit
import SwiftUI

@available(macOS 14, *)
struct RuleConnectionsSheet: View {
    let rule: RouteRule

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var sampler = InterfaceThroughputSampler.shared
    @ObservedObject private var serviceManager = NetworkServiceManager.shared
    @State private var connections: [InternalConnectionItem] = []
    @State private var isScanning = false
    @State private var copied = false

    private var targetCIDRs: [String] { Array(rule.exactCIDRKeys).sorted() }
    private var trackedInterfaceName: String? {
        if rule.isPureCIDRProxy { return "utun\(ProxyTunnelCoordinator.baseDeviceUnit)" }
        if rule.gatewayType == .interface { return rule.gateway }
        if !rule.proxyService.isEmpty, let p = serviceManager.profiles.first(where: { $0.serviceName == rule.proxyService }), !p.bsdDevice.isEmpty {
            return p.bsdDevice
        }
        return serviceManager.profiles.first(where: { !$0.routerGateway.isEmpty && $0.routerGateway == rule.gateway })?.bsdDevice
    }
    private var currentRate: InterfaceRate? { trackedInterfaceName.flatMap { sampler.ratesByInterface[$0] } }
    private var expectedTunLocalIPs: Set<String> {
        Set((0..<ProxyTunnelCoordinator.maxInstances).map { "198.19.\(ProxyTunnelCoordinator.baseThirdOctet + $0).1" })
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
            contentBody
            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
            footerBar
        }
        .frame(width: 580, height: 420)
        .background(ArchitecturalGridBackdrop())
        .onAppear { sampler.retainSampling() }
        .onDisappear { sampler.releaseSampling() }
        .task {
            while !Task.isCancelled {
                await refreshConnections()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(targetCIDRs.joined(separator: ", "))
                        .font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(RouterTheme.inkPrimary).lineLimit(1)
                    Text(rule.isProxyRule ? "TUN 分流" : "物理直连")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(rule.isProxyRule ? RouterTheme.teal : RouterTheme.skyInk)
                        .padding(.horizontal, 6.5).padding(.vertical, 2)
                        .background(rule.isProxyRule ? RouterTheme.tealSoft : RouterTheme.skySoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                HStack(spacing: 8) {
                    if let ifName = trackedInterfaceName {
                        if let rate = currentRate {
                            Text("接口 \(ifName) 总速率  ↓ \(InterfaceThroughputSampler.formatRate(rate.rxBps))  ↑ \(InterfaceThroughputSampler.formatRate(rate.txBps))")
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(RouterTheme.inkSecondary)
                                .help("整张物理/虚拟接口的实时吞吐（含局域网广播与心跳）")
                        } else {
                            Text("出口 \(ifName)").font(.system(size: 11, design: .monospaced)).foregroundStyle(RouterTheme.inkSecondary)
                        }
                    }
                }
            }
            Spacer(minLength: 6)
            Button {
                Task { await refreshConnections() }
            } label: {
                Label(isScanning ? "刷新中" : "刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(SettingsCompactButtonStyle())
            .disabled(isScanning)
        }
        .padding(.horizontal, 18).padding(.vertical, 12).background(RouterTheme.stageHeader)
    }

    @ViewBuilder
    private var contentBody: some View {
        if connections.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "network").font(.system(size: 24)).foregroundStyle(RouterTheme.inkTertiary)
                Text("当前无活跃连接命中此网段").font(.system(size: 13, weight: .semibold)).foregroundStyle(RouterTheme.inkPrimary)
                Text("每 2 秒自动扫描当前用户命中该网段的 TCP/UDP 连接")
                    .font(.system(size: 11)).foregroundStyle(RouterTheme.inkSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(connections.enumerated()), id: \.element.id) { idx, item in
                        connectionRow(item)
                        if idx < connections.count - 1 {
                            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.5).padding(.leading, 18)
                        }
                    }
                }.padding(.vertical, 4)
            }
        }
    }

    private func connectionRow(_ item: InternalConnectionItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(item.processName).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(RouterTheme.inkPrimary).lineLimit(1)
                    Text("PID \(item.pid)").font(.system(size: 10, design: .monospaced)).foregroundStyle(RouterTheme.inkTertiary)
                    Text("\(item.proto) · \(item.stateLabel)").font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(RouterTheme.inkSecondary).padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                Text("\(item.localIP):\(item.localPort)  →  \(item.remoteIP):\(item.remotePort)")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(RouterTheme.inkSecondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            outboundBadge(item.outboundMatch)
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
    }

    @ViewBuilder
    private func outboundBadge(_ match: OutboundMatchKind) -> some View {
        switch match {
        case .expectedDirect(let iface): badgePill("直连 \(iface)", fg: RouterTheme.skyInk, bg: RouterTheme.skySoft)
        case .expectedTun(let iface): badgePill("隧道 \(iface)", fg: RouterTheme.teal, bg: RouterTheme.tealSoft)
        case .drifted(let iface): badgePill("偏离出口 \(iface)", fg: RouterTheme.warning, bg: RouterTheme.warningSoft)
        case .unknown: badgePill("未知出口", fg: RouterTheme.inkTertiary, bg: RouterTheme.surface)
        }
    }

    private func badgePill(_ text: String, fg: Color, bg: Color) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(fg).padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(bg, in: RoundedRectangle(cornerRadius: 6, style: .continuous)).fixedSize()
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text("\(connections.count) 条活跃连接").font(.system(size: 11, design: .monospaced)).foregroundStyle(RouterTheme.inkSecondary)
            Spacer()
            Button(copied ? "已复制" : "复制") { copyConnections() }.buttonStyle(SettingsCompactButtonStyle()).disabled(connections.isEmpty)
            Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(SettingsCompactButtonStyle(prominent: true))
        }
        .padding(.horizontal, 18).padding(.vertical, 10).background(RouterTheme.stageHeader)
    }

    @MainActor
    private func refreshConnections() async {
        isScanning = true; defer { isScanning = false }
        let ipMap = Dictionary(
            serviceManager.profiles.filter { !$0.bsdDevice.isEmpty && !$0.ipv4Address.isEmpty }.map { ($0.bsdDevice, $0.ipv4Address) },
            uniquingKeysWith: { first, _ in first }
        )
        connections = await InternalSocketInspector.scanConnections(
            matchingCIDRs: targetCIDRs,
            expectedDirectInterface: rule.isProxyRule ? nil : trackedInterfaceName,
            expectedTunLocalIPs: expectedTunLocalIPs,
            interfaceIPMap: ipMap
        )
    }

    private func copyConnections() {
        let lines = connections.map { "\($0.processName)(\($0.pid)) \($0.proto) \($0.localIP):\($0.localPort) -> \($0.remoteIP):\($0.remotePort) [\($0.stateLabel)]" }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        copied = true; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}
