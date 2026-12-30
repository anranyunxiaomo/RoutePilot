//
//  ConnectivityDiagView.swift
//  StaticRouteHelper
//
//  链路连通性与路由命中仿真诊断工作台：输入任意 IP/域名:端口，一键验证规则命中、内核真实出口与 TCP/代理握手耗时。
//

import SwiftData
import SwiftUI

@available(macOS 14, *)
struct ConnectivityDiagView: View {
    @Binding var pendingTarget: String?
    @Query(sort: \RouteRule.createdAt) private var allRules: [RouteRule]

    @State private var targetInput: String = ""
    @State private var isRunning = false
    @State private var report: ConnectivityDiagReport? = nil
    @State private var copied = false

    private var quickSuggestions: [String] {
        var list: [String] = []
        for r in allRules where r.isActive {
            if r.isProxyRule {
                if let first = r.proxyTargetList.first, !first.isEmpty {
                    let clean = first.components(separatedBy: "/").first ?? first
                    list.append("\(clean):443")
                }
            } else if !r.gateway.isEmpty && RouteValidator.isValidIPv4(r.gateway) {
                list.append("\(r.gateway):22")
            }
        }
        if list.isEmpty {
            list = ["20.70.16.204:22", "20.70.16.207:9003", "1.1.1.1:443"]
        }
        return Array(NSOrderedSet(array: list).compactMap { $0 as? String }.prefix(4))
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspacePageHeader(
                kicker: "DIAGNOSTICS",
                title: "连通性诊断",
                subtitle: "DNS · 规则命中 · 内核出口 · TCP 握手"
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    inputPanel
                    if let report {
                        reportSection(report)
                    } else {
                        emptyHintCard
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 18)
            }
        }
        .onAppear { consumePendingTarget() }
        .onChange(of: pendingTarget) { _, _ in consumePendingTarget() }
    }

    private func consumePendingTarget() {
        guard let target = pendingTarget, !target.isEmpty else { return }
        targetInput = target
        pendingTarget = nil
        Task { await startDiag() }
    }

    private var inputPanel: some View {
        DinggaoStageCard(cornerRadius: 18) {
            HStack(spacing: 8) {
                Text("DIAGNOSTIC PROBE")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(1.15)
                    .foregroundStyle(RouterTheme.inkTertiary)
                Spacer()
                Text("DNS · 规则命中 · 内核出口 · TCP 握手")
                    .font(.system(size: 10.5))
                    .foregroundStyle(RouterTheme.inkTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    LiquidGlassSearchInput(
                        icon: "magnifyingglass",
                        placeholder: "输入目标 IP:端口 或 域名:端口（如 20.70.16.204:3306）",
                        text: $targetInput
                    ) { Task { await startDiag() } }

                    ExplicitActionChip(
                        title: isRunning ? "诊断中…" : "开始诊断",
                        icon: isRunning ? "hourglass" : "play.fill",
                        style: .prominent
                    ) {
                        Task { await startDiag() }
                    }
                    .disabled(isRunning || targetInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                LiquidGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        Text("快速填入:")
                            .font(.caption)
                            .foregroundStyle(RouterTheme.inkSecondary)
                        ForEach(quickSuggestions, id: \.self) { item in
                            Button {
                                targetInput = item
                                Task { await startDiag() }
                            } label: {
                                Text(item)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(RouterTheme.inkPrimary)
                                    .padding(.horizontal, 9.5)
                                    .padding(.vertical, 4)
                                    .liquidGlassCapsule(interactive: true)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func reportSection(_ rep: ConnectivityDiagReport) -> some View {
        DinggaoStageCard(cornerRadius: 18) {
            HStack(spacing: 8) {
                Image(systemName: rep.overallOK ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(rep.overallOK ? RouterTheme.success : RouterTheme.danger)
                Text(rep.overallOK ? "链路诊断通过：\(rep.host):\(rep.port)" : "链路存在阻断：\(rep.host):\(rep.port)")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(RouterTheme.inkPrimary)
                Spacer()
                ExplicitActionChip(
                    title: copied ? "已复制报告" : "复制诊断报告",
                    icon: copied ? "checkmark" : "doc.on.doc",
                    compact: true
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(rep.plainTextSummary, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        } content: {
            VStack(spacing: 0) {
                ForEach(Array(rep.steps.enumerated()), id: \.element.id) { idx, step in
                    if idx > 0 { Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75).padding(.leading, 48) }
                    stepRow(step)
                }
            }
        }
    }

    private func stepRow(_ step: DiagStepResult) -> some View {
        let tint: Color = {
            switch step.status {
            case .ok: return RouterTheme.success
            case .warning: return RouterTheme.warning
            case .failed: return RouterTheme.danger
            case .info: return RouterTheme.accent
            }
        }()
        return HStack(alignment: .top, spacing: 12) {
            Text("\(step.index)")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(tint, in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(step.title)
                        .font(.system(size: 12.5, weight: .semibold))
                    if let ms = step.latencyMs {
                        Text("\(ms) ms")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(tint.opacity(0.12), in: Capsule())
                    }
                }
                Text(step.summary)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(step.status == .failed ? RouterTheme.danger : .primary)
                    .textSelection(.enabled)
                if !step.detail.isEmpty {
                    Text(step.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var emptyHintCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "stethoscope")
                .font(.system(size: 30))
                .foregroundStyle(RouterTheme.accent.opacity(0.75))
            Text("输入任意内网 IP 或域名端口，一键定位路由与代理链路")
                .font(.headline)
            Text("自动核验 DNS 解析、本应用受管规则命中情况、macOS 内核真实出口网卡，并实测目标端口 TCP 建连耗时。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .modernCardSurface(cornerRadius: 18)
    }

    @MainActor
    private func startDiag() async {
        let q = targetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isRunning = true
        defer { isRunning = false }
        let snapshots: [RuleDiagSnapshot] = allRules.map { r in
            RuleDiagSnapshot(
                isProxy: r.isProxyRule,
                isActive: r.isActive,
                cidr: r.cidrNotation,
                network: r.network,
                prefixLength: r.prefixLength,
                gateway: r.gateway,
                proxyPort: r.proxyPort,
                proxyService: r.proxyService,
                proxyTargets: r.proxyTargetList
            )
        }
        let devMap = SystemProxyExecutor.cachedHardwarePortDeviceMap()
        report = await RouteDiagnosticsRunner.run(rawTarget: q, rules: snapshots, serviceDeviceMap: devMap)
    }
}
