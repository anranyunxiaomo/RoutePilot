//
//  SidebarView.swift
//  StaticRouteHelper
//

import SwiftUI
import SwiftData

// MARK: - SidebarView (macOS 14+)

@available(macOS 14, *)
struct SidebarView: View {
    @Binding var selection: SidebarItem?
    @EnvironmentObject private var routerService: RouterService
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \RouteGroup.sortOrder) private var groups: [RouteGroup]
    @Query private var allRoutes: [RouteRule]

    @State private var showAddGroupSheet = false
    @State private var groupToRename: RouteGroup? = nil
    @State private var groupToDelete: RouteGroup? = nil
    @State private var groupForAutoTrigger: RouteGroup? = nil
    @State private var hoveredItem: SidebarItem? = nil

    private var activeRulesCount: Int { allRoutes.filter(\.isActive).count }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        sidebarSectionTitle("WORKSPACE", "规则工作台")
                        sidebarRow(item: .allRoutes, title: String(localized: "sidebar.all_routes"), icon: "point.topleft.down.curvedto.point.bottomright.up", iconColor: RouterTheme.opticalBlue) {
                            Text(activeRulesCount > 0 ? "\(activeRulesCount)/\(allRoutes.count)" : "\(allRoutes.count)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(selection == .allRoutes ? RouterTheme.skyInk : RouterTheme.inkTertiary)
                                .padding(.horizontal, 6.5).padding(.vertical, 2)
                                .background((selection == .allRoutes ? RouterTheme.opticalBlue.opacity(0.12) : RouterTheme.surface), in: Capsule())
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center) {
                            sidebarSectionTitle("GROUPS", String(localized: "sidebar.section.groups"))
                            Spacer()
                            Button { showAddGroupSheet = true } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(RouterTheme.inkSecondary)
                                    .frame(width: 22, height: 22)
                                    .background(RouterTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "sidebar.toolbar.add_group.tooltip"))
                        }

                        if groups.isEmpty {
                            Text("暂无自定义分组")
                                .font(.system(size: 11))
                                .foregroundStyle(RouterTheme.inkTertiary)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                        } else {
                            ForEach(groups) { group in
                                let item = SidebarItem.group(group)
                                sidebarRow(item: item, title: group.name, icon: group.iconName ?? "folder.fill", iconColor: RouterTheme.indigo) {
                                    HStack(spacing: 4) {
                                        if group.hasAutoTrigger {
                                            Image(systemName: "bolt.badge.automatic")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(RouterTheme.skyInk)
                                                .help("已开启自动触发：\(group.autoTriggerService)\(group.autoTriggerSubnetPrefix.isEmpty ? "" : " (\(group.autoTriggerSubnetPrefix)*)")")
                                        }
                                        Text("\(group.routes.count)").font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(selection == item ? RouterTheme.skyInk : RouterTheme.inkTertiary)
                                        ExplicitActionMenuButton(title: "", icon: "ellipsis", compact: true, actions: groupGlassMenuItems(for: group))
                                            .help("分组操作（激活、自动触发、重命名或删除）")
                                    }
                                }
                                .contextMenu { groupContextMenuItems(for: group) }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        sidebarSectionTitle("INSIGHTS", "诊断与路由表")
                        sidebarRow(item: .connectivityDiag, title: "连通性诊断", icon: "stethoscope", iconColor: RouterTheme.opticalBlue) { EmptyView() }
                        sidebarRow(item: .systemRoutes, title: String(localized: "sidebar.system.route_table"), icon: "list.bullet.rectangle.portrait", iconColor: RouterTheme.skyAccent) { EmptyView() }
                    }
                }
                .padding(.horizontal, 11)
                .padding(.top, 12)
                .padding(.bottom, 12)
            }

            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
            bottomRateFooter
        }
        .background(RouterTheme.canvasBackground.opacity(0.92))
        .overlay(alignment: .trailing) {
            Rectangle().fill(RouterTheme.hairlineBorder).frame(width: 0.75)
        }
        .sheet(isPresented: $showAddGroupSheet) { AddGroupSheet() }
        .sheet(item: $groupToRename) { group in RenameGroupSheet(group: group) }
        .sheet(item: $groupForAutoTrigger) { group in GroupAutoTriggerSheet(group: group) }
        .alert(
            String(localized: "sidebar.group.alert.delete.title").replacing("%@", with: groupToDelete?.name ?? ""),
            isPresented: Binding(get: { groupToDelete != nil }, set: { if !$0 { groupToDelete = nil } })
        ) {
            Button(String(localized: "sidebar.group.alert.delete.confirm"), role: .destructive) {
                if let group = groupToDelete { deleteGroup(group) }
                groupToDelete = nil
            }
            Button(String(localized: "sidebar.group.alert.delete.cancel"), role: .cancel) { groupToDelete = nil }
        } message: {
            Text(String(localized: "sidebar.group.alert.delete.message"))
        }
    }

    private func sidebarSectionTitle(_ kicker: String, _ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(RouterTheme.inkTertiary)
            .padding(.horizontal, 8).padding(.bottom, 2)
    }

    private func sidebarRow<Trailing: View>(item: SidebarItem, title: String, icon: String, iconColor: Color, @ViewBuilder trailing: () -> Trailing) -> some View {
        let isSelected = (selection == item)
        let isHovered = (hoveredItem == item && !isSelected)
        return Button { withAnimation(RouterTheme.fluidSpring) { selection = item } } label: {
            HStack(spacing: 8.5) {
                Image(systemName: icon).font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? RouterTheme.skyInk : iconColor).frame(width: 18)
                Text(title).font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? RouterTheme.skyInk : RouterTheme.inkPrimary).lineLimit(1)
                Spacer(minLength: 4)
                trailing()
            }
            .padding(.horizontal, 9).padding(.vertical, 6.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if isHovered { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(RouterTheme.surface.opacity(0.7)) } }
            .modifier(SidebarSelectionGlassModifier(isSelected: isSelected))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hoveredItem = $0 ? item : (hoveredItem == item ? nil : hoveredItem) }
    }

    private func groupGlassMenuItems(for group: RouteGroup) -> [GlassMenuAction] {
        let empty = group.routes.isEmpty
        return [
            .item("仅激活此分组（停用其他）", icon: "bolt.circle", disabled: empty) {
                Task {
                    let targetIDs = Set(group.routes.map(\.id))
                    let othersToStop = allRoutes.filter { $0.isActive && !targetIDs.contains($0.id) }
                    if !othersToStop.isEmpty { _ = await routerService.deactivateRoutes(othersToStop, allRules: allRoutes) }
                    _ = await routerService.activateRoutes(group.routes, allRules: allRoutes)
                    modelContext.saveOrLog(operation: "SidebarView.switchExclusiveGroup")
                }
            },
            .item(String(localized: "sidebar.group.context.activate_all"), icon: "play.fill", disabled: empty) {
                Task { _ = await routerService.activateRoutes(group.routes, allRules: allRoutes); modelContext.saveOrLog(operation: "SidebarView.activateGroup") }
            },
            .item(String(localized: "sidebar.group.context.deactivate_all"), icon: "stop.fill", disabled: empty) {
                Task { _ = await routerService.deactivateRoutes(group.routes, allRules: allRoutes); modelContext.saveOrLog(operation: "SidebarView.deactivateGroup") }
            },
            .divider,
            .item(String(localized: "sidebar.group.context.enable_auto_activate"), icon: "bolt.fill", disabled: empty) {
                for rule in group.routes { rule.autoActivate = true }
                modelContext.saveOrLog(operation: "SidebarView.enableGroupAutoActivate")
            },
            .item(String(localized: "sidebar.group.context.disable_auto_activate"), icon: "bolt.slash", disabled: empty) {
                for rule in group.routes { rule.autoActivate = false }
                modelContext.saveOrLog(operation: "SidebarView.disableGroupAutoActivate")
            },
            .divider,
            .item(group.hasAutoTrigger ? "编辑自动触发条件…" : "设置自动触发条件…", icon: "bolt.badge.automatic") { groupForAutoTrigger = group },
            .item(String(localized: "sidebar.group.context.rename"), icon: "pencil") { groupToRename = group },
            .item(String(localized: "sidebar.group.context.delete"), icon: "trash", destructive: true) { groupToDelete = group }
        ]
    }

    @ViewBuilder
    private func groupContextMenuItems(for group: RouteGroup) -> some View {
        ForEach(groupGlassMenuItems(for: group)) { item in
            if item.isDivider {
                Divider()
            } else {
                Button(item.title, role: item.isDestructive ? .destructive : nil, action: item.action)
                    .disabled(item.isDisabled)
            }
        }
    }

    private var bottomRateFooter: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle().fill(routerService.helperStatus == .installed ? RouterTheme.success : RouterTheme.warning).frame(width: 6, height: 6)
                Text(routerService.helperStatus == .installed ? "Helper 就绪" : "Helper 待授权").font(.caption2).foregroundStyle(RouterTheme.inkSecondary)
            }
            Spacer()
            SettingsNavigator.Entry {
                Image(systemName: "gearshape").font(.system(size: 12, weight: .semibold)).frame(width: 22, height: 18)
            }
            .buttonStyle(LiquidGlassButtonStyle(compact: true))
            .help(String(localized: "sidebar.toolbar.settings.tooltip"))
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private func deleteGroup(_ group: RouteGroup) {
        if case .group(let selected) = selection, selected.id == group.id { selection = .allRoutes }
        for route in group.routes { route.groups.removeAll { $0.id == group.id } }
        modelContext.delete(group)
        modelContext.saveOrLog(operation: "SidebarView.deleteGroup")
    }
}

/// 原生极净侧边栏选中态（8pt 连续圆角柔蓝填充）
@available(macOS 14, *)
private struct SidebarSelectionGlassModifier: ViewModifier {
    let isSelected: Bool
    func body(content: Content) -> some View {
        if isSelected {
            content
                .background(RouterTheme.opticalBlue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            content
        }
    }
}
