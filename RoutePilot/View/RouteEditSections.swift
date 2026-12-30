//
//  RouteEditSections.swift
//  StaticRouteHelper
//
//  规则编辑弹窗中的 Dinggao 表单卡片子组件：命令导入、转发目标、分组与自启策略。
//

import SwiftUI

/// 规则列表区块头部（精简专业防变形：左侧分段筛选，右侧统一「批量操作 ⌄」与「+ 新增规则」主按钮）
@available(macOS 14, *)
struct RouteRulesSectionHeader: View {
    let totalCount: Int
    let filteredCount: Int
    let activeCount: Int
    let allAutoActivate: Bool
    let isBatchOperating: Bool
    @Binding var kindFilter: RuleListKindFilter
    let onActivateAll: () -> Void
    let onDeactivateAll: () -> Void
    let onSetBatchAuto: (Bool) -> Void
    let onAddRule: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Text("路由与分流规则").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(RouterTheme.inkPrimary).fixedSize()
                Text("\(activeCount)/\(filteredCount)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(activeCount > 0 ? RouterTheme.skyInk : RouterTheme.inkSecondary)
                    .padding(.horizontal, 7.5).padding(.vertical, 2)
                    .background(activeCount > 0 ? RouterTheme.skySoft : RouterTheme.surface, in: Capsule())
                    .overlay(Capsule().stroke(activeCount > 0 ? RouterTheme.skyAccent.opacity(0.45) : RouterTheme.hairlineBorder, lineWidth: 0.7))
                    .fixedSize()
            }
            SegmentedCapsulePicker(items: RuleListKindFilter.allCases, selection: $kindFilter, title: \.label).fixedSize().padding(.leading, 4)
            Spacer(minLength: 6)

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    if totalCount > 0 {
                        ExplicitActionMenuButton(title: "批量操作", icon: "checklist", actions: [
                            .item("全部激活", icon: "play.fill", disabled: isBatchOperating || activeCount == totalCount, action: onActivateAll),
                            .item("全部停用", icon: "stop.fill", disabled: isBatchOperating || activeCount == 0, action: onDeactivateAll),
                            .divider,
                            .item("全部开启自动恢复", icon: "bolt.fill", disabled: allAutoActivate) { onSetBatchAuto(true) },
                            .item("全部关闭自动恢复", icon: "bolt.slash") { onSetBatchAuto(false) }
                        ])
                    }

                    ExplicitActionChip(title: "新增规则", icon: "plus", style: .prominent, compact: true, action: onAddRule)
                }
            }
        }
    }
}

@available(macOS 14, *)
struct RouteEditSheetHeader: View {
    let isEditing: Bool
    let mode: ForwardRuleMode

    var body: some View {
        HStack(spacing: 12) {
            SquircleIconBadge(
                systemName: mode == .proxy ? "network.badge.shield.half.filled" : "point.topleft.down.curvedto.point.bottomright.up",
                tint: mode == .proxy ? RouterTheme.teal : RouterTheme.opticalBlue,
                secondaryTint: RouterTheme.indigo, filled: true, size: 36, iconSize: 15
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(isEditing ? "RULE EDITOR · UPDATE" : "RULE EDITOR · NEW")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(RouterTheme.inkTertiary)
                Text(isEditing ? "编辑路由与分流规则" : "新增路由与分流规则")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(RouterTheme.inkPrimary)
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(RouterTheme.stageHeader)
    }
}

/// 统一 Dinggao 表单分组卡：等宽微标头 + 素净圆角卡片 + 可选底部辅助说明
@available(macOS 14, *)
struct GlassFormCard<Content: View>: View {
    let kicker: String; let title: String; var footer: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !title.isEmpty {
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(RouterTheme.inkPrimary).padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .modernCardSurface(cornerRadius: 14)
            if let footer, !footer.isEmpty {
                Text(footer).font(.system(size: 11, design: .monospaced)).foregroundStyle(RouterTheme.inkTertiary).textSelection(.enabled).padding(.horizontal, 4)
            }
        }
    }
}

@available(macOS 14, *)
struct RouteEditQuickCommandSection: View {
    @Binding var commandInput: String; let parseMessage: String?; let parseSuccess: Bool; let onParse: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "terminal").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(RouterTheme.inkTertiary)
                TextField("", text: $commandInput, prompt: Text("粘贴 route add 或 networksetup 命令自动填充（可选）"))
                    .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced)).onSubmit(onParse)
                Button("识别", action: onParse).buttonStyle(LiquidGlassButtonStyle(compact: true))
                    .disabled(commandInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 12).padding(.vertical, 7).modernCardSurface(cornerRadius: 13)
            if let msg = parseMessage {
                Text(msg).font(.system(size: 11, weight: .medium)).foregroundStyle(parseSuccess ? RouterTheme.success : RouterTheme.danger).padding(.horizontal, 4)
            }
        }
    }
}

@available(macOS 14, *)
struct RouteEditDestinationSection: View {
    @Binding var mode: ForwardRuleMode
    @Binding var network: String
    @Binding var prefixLength: Int
    @Binding var proxyTargets: String
    let networkError: String?
    let prefixLengthError: String?
    var proxyTargetsError: String? = nil
    var showHTTPOnlyTunHint: Bool = false
    let onValidateNetwork: () -> Void

    private var normalizedPreviewHint: String {
        let trimmed = network.trimmingCharacters(in: .whitespaces)
        let mask = IPv4CIDRUtils.maskString(for: prefixLength)
        if let norm = IPv4CIDRUtils.normalizeNetwork(ip: trimmed, prefixLength: prefixLength), norm.network != trimmed {
            return "掩码 \(mask)，保存时自动修正网络位为 \(norm.network)/\(prefixLength)"
        }
        return "子网掩码 \(mask)"
    }

    var body: some View {
        GlassFormCard(kicker: "TARGET", title: "转发方式与目标", footer: mode == .route ? normalizedPreviewHint : nil) {
            HStack {
                Text("转发方式").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                Spacer()
                SegmentedCapsulePicker(items: ForwardRuleMode.allCases, selection: $mode, title: \.label)
                    .fixedSize()
            }
            .padding(.vertical, 3)

            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75).padding(.vertical, 8)

            if mode == .route {
                HStack(spacing: 8) {
                    Text("目标 IPv4 网段").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                    Spacer()
                    HStack(spacing: 5) {
                        TextField("", text: $network, prompt: Text("如 20.70.0.0"))
                            .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .frame(width: 148)
                            .background(RouterTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                            .onChange(of: network) { _, _ in onValidateNetwork() }
                        Text("/").foregroundStyle(RouterTheme.inkTertiary).font(.system(size: 13, weight: .semibold, design: .monospaced))
                        TextField("", value: $prefixLength, format: .number, prompt: Text("24"))
                            .textFieldStyle(.plain).multilineTextAlignment(.center)
                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 5)
                            .frame(width: 50)
                            .background(RouterTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                    }
                }
                .padding(.vertical, 2)
                if let err = networkError { Text(err).font(.caption).foregroundStyle(RouterTheme.danger).padding(.top, 4) }
                if let err = prefixLengthError { Text(err).font(.caption).foregroundStyle(RouterTheme.danger).padding(.top, 2) }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("分流目标（必填，IP / CIDR / 内网域名，禁止 0.0.0.0/0）")
                        .font(.system(size: 11.5)).foregroundStyle(RouterTheme.inkSecondary)
                    TextEditor(text: $proxyTargets)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 58).scrollContentBackground(.hidden).padding(7)
                        .background(RouterTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.75))
                    if let err = proxyTargetsError {
                        Text(err).font(.caption).foregroundStyle(RouterTheme.danger)
                    } else if showHTTPOnlyTunHint {
                        Text("纯 HTTP 的 TUN 通道仅转发 TCP，如需 UDP/内网 DNS 请勾选 SOCKS5")
                            .font(.caption).foregroundStyle(RouterTheme.inkTertiary)
                    }
                }
            }
        }
    }
}

@available(macOS 14, *)
struct RouteEditOptionsSection: View {
    let allGroups: [RouteGroup]
    @Binding var selectedGroupIDs: Set<UUID>
    @Binding var autoActivate: Bool
    let commandPreview: String?

    var body: some View {
        GlassFormCard(kicker: "AUTOMATION", title: "自动化与分组", footer: commandPreview) {
            HStack {
                Text("网卡上线或应用启动时自动恢复激活")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                Spacer()
                Toggle("", isOn: $autoActivate).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(RouterTheme.opticalBlue)
            }
            .padding(.vertical, 2)

            if !allGroups.isEmpty {
                Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75).padding(.vertical, 8)
                HStack(alignment: .center, spacing: 8) {
                    Text("所属分组").font(.system(size: 12.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                    Spacer()
                    LiquidGlassGroup(spacing: 6) {
                        HStack(spacing: 6) {
                            ForEach(allGroups) { group in
                                let picked = selectedGroupIDs.contains(group.id)
                                Button {
                                    withAnimation(RouterTheme.fluidSpring) {
                                        if picked { selectedGroupIDs.remove(group.id) } else { selectedGroupIDs.insert(group.id) }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        if picked { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
                                        Text(group.name).font(.system(size: 11, weight: picked ? .semibold : .medium))
                                    }
                                    .foregroundStyle(picked ? RouterTheme.skyInk : RouterTheme.inkSecondary)
                                    .padding(.horizontal, 9.5).padding(.vertical, 4.5)
                                    .liquidGlassCapsule(softTint: picked ? RouterTheme.opticalBlue : nil, interactive: true)
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

/// 编辑弹窗中的 CIDR 网段重叠 / 路由冲突提醒区
@available(macOS 14, *)
struct RouteConflictNoticeSection: View {
    let mode: ForwardRuleMode; let network: String; let prefixLength: Int
    let proxyTargets: String; let excludingRuleID: UUID?; let allRules: [RouteRule]

    private var warnings: [RouteConflictWarning] {
        let candidates: [(String, Int)] = mode == .route
            ? (IPv4CIDRUtils.normalizeNetwork(ip: network.trimmingCharacters(in: .whitespaces), prefixLength: prefixLength).map { [($0.network, prefixLength)] } ?? [])
            : proxyTargets.components(separatedBy: CharacterSet(charactersIn: ",\n; ")).compactMap { IPv4CIDRUtils.parseCIDR($0) }.map { ($0.network, $0.prefixLength) }
        return RouteConflictDetector.detect(candidateCIDRs: candidates, candidateIsProxy: mode == .proxy, excludingRuleID: excludingRuleID, against: allRules)
    }

    var body: some View {
        if !warnings.isEmpty {
            GlassFormCard(kicker: "CONFLICT", title: "同网段通道提示（激活时将自动互斥切换）") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(warnings.prefix(3)) { w in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(RouterTheme.warning).padding(.top, 1)
                            Text(w.message).font(.system(size: 11.5)).foregroundStyle(RouterTheme.inkPrimary)
                        }
                    }
                }
            }
        }
    }
}
