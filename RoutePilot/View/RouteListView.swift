//
//  RouteListView.swift
//  StaticRouteHelper
//
//  macOS 27 现代工作台：Liquid Glass 原生窗口工具栏 + Bento 网卡卡片矩阵 + 悬浮规则卡片列表。
//

import SwiftUI
import SwiftData
import ServiceManagement

@available(macOS 14, *)
struct RouteListView: View {
    let group: RouteGroup?

    @EnvironmentObject private var routerService: RouterService
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var serviceManager = NetworkServiceManager.shared
    @ObservedObject private var splitDNS = SplitDNSManager.shared
    @Query(sort: \RouteRule.createdAt) private var allRoutes: [RouteRule]

    @State private var searchQuery: String = ""
    @State private var kindFilter: RuleListKindFilter = .all
    @State private var serviceFilter: String? = nil
    @State private var preselectedServiceForAdd: String? = nil
    @State private var showAddSheet = false
    @State private var showSplitDNSSheet = false
    @State private var routeToEdit: RouteRule? = nil
    @State private var routeToDelete: RouteRule? = nil
    @State private var routeToAssignGroups: RouteRule? = nil
    @State private var routeToInspectConnections: RouteRule? = nil
    @State private var activationError: RouterError? = nil
    @State private var showActivationError = false
    @State private var isBatchOperating = false
    @State private var batchErrorMessage: String? = nil

    private var groupRoutes: [RouteRule] { group.map { g in allRoutes.filter { $0.groups.contains { $0.id == g.id } } } ?? allRoutes }
    private var activeCount: Int { groupRoutes.filter(\.isActive).count }
    private var title: String { group?.name ?? String(localized: "route.list.all_routes.title") }

    private var filteredRoutes: [RouteRule] {
        let q = searchQuery.trimmingCharacters(in: .whitespaces).lowercased()
        return groupRoutes.filter { rule in
            switch kindFilter {
            case .all: break
            case .staticRoute: if rule.isProxyRule { return false }
            case .proxyAndTun: if !rule.isProxyRule { return false }
            }
            if let svcFilter = serviceFilter {
                let prof = serviceManager.profiles.first { $0.serviceName == svcFilter }
                let matchesExplicit = (rule.proxyService == svcFilter)
                let matchesIf = (prof != nil && !prof!.bsdDevice.isEmpty && rule.gateway == prof!.bsdDevice)
                let matchesGw = (prof != nil && !prof!.routerGateway.isEmpty && rule.gateway == prof!.routerGateway)
                if !(matchesExplicit || matchesIf || matchesGw) { return false }
            }
            guard !q.isEmpty else { return true }
            let svcLabel = serviceManager.displayLabel(forService: rule.proxyService).lowercased()
            return rule.cidrNotation.lowercased().contains(q)
                || rule.gateway.lowercased().contains(q)
                || rule.proxyService.lowercased().contains(q)
                || svcLabel.contains(q)
                || rule.proxyTargets.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspacePageHeader(
                kicker: group == nil ? "ROUTING WORKSPACE" : "ROUTE GROUP",
                title: title,
                subtitle: "\(groupRoutes.count) 条规则 · \(activeCount) 已生效",
                searchText: $searchQuery,
                searchPlaceholder: "搜索网段、网卡业务或网关"
            ) {
                ExplicitActionChip(
                    title: splitDNS.activeCount > 0 ? "内网 DNS · \(splitDNS.activeCount)" : "内网 DNS",
                    icon: "server.rack",
                    style: splitDNS.activeCount > 0 ? .active(RouterTheme.indigo) : .neutral,
                    compact: true
                ) { showSplitDNSSheet = true }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if group == nil {
                        NetworkServicesDeckView(
                            serviceFilter: $serviceFilter,
                            onAddRuleForService: { svc in
                                preselectedServiceForAdd = svc
                                showAddSheet = true
                            }
                        )
                    }

                    DinggaoStageCard(cornerRadius: 18) {
                        RouteRulesSectionHeader(
                            totalCount: groupRoutes.count,
                            filteredCount: filteredRoutes.count,
                            activeCount: activeCount,
                            allAutoActivate: !groupRoutes.isEmpty && groupRoutes.allSatisfy(\.autoActivate),
                            isBatchOperating: isBatchOperating,
                            kindFilter: $kindFilter,
                            onActivateAll: { Task { await performBatch(activate: true) } },
                            onDeactivateAll: { Task { await performBatch(activate: false) } },
                            onSetBatchAuto: { setBatchAutoActivate($0) },
                            onAddRule: {
                                preselectedServiceForAdd = serviceFilter
                                showAddSheet = true
                            }
                        )
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    } content: {
                        if groupRoutes.isEmpty {
                            emptyRulesCard
                        } else if filteredRoutes.isEmpty {
                            filteredEmptyCard
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(filteredRoutes.enumerated()), id: \.element.id) { idx, rule in
                                    RouteCardRowView(
                                        rule: rule,
                                        allRules: allRoutes,
                                        routerService: routerService,
                                        isBatchOperating: isBatchOperating,
                                        onToggleAutoActivate: {
                                            rule.autoActivate.toggle()
                                            modelContext.saveOrLog(operation: "RouteListView.toggleAutoActivate")
                                            if rule.autoActivate && !rule.isActive {
                                                routerService.manuallyDeactivatedIDs.remove(rule.id)
                                                Task { await routerService.autoRestoreRoutesIfNeeded(allRoutes, reason: "autoToggle") }
                                            }
                                        },
                                        onEdit: { routeToEdit = rule },
                                        onAssignGroups: { routeToAssignGroups = rule },
                                        onDelete: { routeToDelete = rule },
                                        onInspectConnections: { routeToInspectConnections = rule },
                                        onError: { error in
                                            if routerService.smAppServiceRecoveryState == nil {
                                                activationError = error
                                                showActivationError = true
                                            }
                                        }
                                    )
                                    if idx < filteredRoutes.count - 1 {
                                        Rectangle()
                                            .fill(RouterTheme.hairlineBorder)
                                            .frame(height: 0.75)
                                            .padding(.leading, 36)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 18)
            }
        }
        .onAppear { serviceManager.refresh() }
        .overlay(alignment: .bottom) {
            if let notice = routerService.lastSwitchNotice {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.left.arrow.right.circle.fill").font(.system(size: 12)).foregroundStyle(RouterTheme.skyInk)
                    Text(notice).font(.system(size: 11.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .liquidGlassCapsule(softTint: RouterTheme.opticalBlue, interactive: false)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: routerService.lastSwitchNotice) { _, next in
            guard let next else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if routerService.lastSwitchNotice == next { withAnimation { routerService.lastSwitchNotice = nil } }
            }
        }
        .sheet(isPresented: $showAddSheet) { RouteEditSheet(existingRule: nil, preselectedGroup: group, preselectedService: preselectedServiceForAdd) }
        .sheet(isPresented: $showSplitDNSSheet) { SplitDNSManagerSheet() }
        .sheet(item: $routeToEdit) { rule in RouteEditSheet(existingRule: rule, preselectedGroup: nil, preselectedService: nil) }
        .sheet(item: $routeToAssignGroups) { rule in AssignGroupsSheet(rule: rule) }
        .sheet(item: $routeToInspectConnections) { rule in RuleConnectionsSheet(rule: rule) }
        .alert(String(localized: "route.list.alert.delete.title"), isPresented: Binding(get: { routeToDelete != nil }, set: { if !$0 { routeToDelete = nil } })) {
            Button(String(localized: "route.list.alert.delete.confirm"), role: .destructive) { if let rule = routeToDelete { performDelete(rule) }; routeToDelete = nil }
            Button(String(localized: "Cancel"), role: .cancel) { routeToDelete = nil }
        } message: {
            Text(routeToDelete?.isActive == true ? String(localized: "route.list.alert.delete.active_message") : String(localized: "route.list.alert.delete.message"))
        }
        .alert(String(localized: "route.list.alert.activation_error.title"), isPresented: $showActivationError) {
            Button(String(localized: "route.list.alert.activation_error.confirm"), role: .cancel) {}
        } message: { Text(activationError?.localizedDescription ?? String(localized: "route.list.alert.activation_error.unknown")) }
        .alert(String(localized: "route.list.batch.error.title"), isPresented: Binding(get: { batchErrorMessage != nil }, set: { if !$0 { batchErrorMessage = nil } })) {
            Button(String(localized: "route.list.alert.activation_error.confirm"), role: .cancel) { batchErrorMessage = nil }
        } message: { Text(batchErrorMessage ?? "") }
        .alert(String(localized: "route.list.recovery.alert.title"), isPresented: Binding(get: { routerService.smAppServiceRecoveryState != nil }, set: { if !$0 { routerService.clearSMAppServiceRecoveryState() } })) {
            if routerService.smAppServiceRecoveryState?.canAutoReinstall == true { Button(String(localized: "route.list.recovery.alert.auto_reinstall")) { performAutoReinstall() } }
            Button(String(localized: "route.list.recovery.alert.open_settings")) { SMAppService.openSystemSettingsLoginItems(); routerService.clearSMAppServiceRecoveryState() }
            Button(String(localized: "route.list.recovery.alert.cancel"), role: .cancel) { routerService.clearSMAppServiceRecoveryState() }
        } message: { Text(routerService.smAppServiceRecoveryState?.errorMessage ?? String(localized: "route.list.recovery.alert.message")) }
    }

    private var emptyRulesCard: some View {
        VStack(spacing: 12) {
            SquircleIconBadge(systemName: "point.topleft.down.curvedto.point.bottomright.up", tint: RouterTheme.skyInk, size: 42, iconSize: 18)
            Text("暂无路由或代理分流规则")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(RouterTheme.inkPrimary)
            Text("点击右上角「新增规则」或上方网卡「配规则」即可快速绑定业务出口")
                .font(.system(size: 12))
                .foregroundStyle(RouterTheme.inkSecondary)
            ExplicitActionChip(title: "新增规则", icon: "plus", style: .prominent) {
                preselectedServiceForAdd = nil
                showAddSheet = true
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private var filteredEmptyCard: some View {
        HStack(spacing: 12) {
            SquircleIconBadge(systemName: "magnifyingglass", tint: RouterTheme.inkSecondary, size: 32, iconSize: 14)
            Text("未找到符合当前筛选条件的规则")
                .font(.system(size: 12.5))
                .foregroundStyle(RouterTheme.inkSecondary)
            Spacer()
            ExplicitActionChip(title: "重置筛选", icon: "arrow.counterclockwise", style: .neutral, compact: true) {
                withAnimation(RouterTheme.fluidSpring) {
                    searchQuery = ""
                    kindFilter = .all
                    serviceFilter = nil
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 18)
    }

    private func setBatchAutoActivate(_ enabled: Bool) {
        for rule in groupRoutes { rule.autoActivate = enabled }
        modelContext.saveOrLog(operation: enabled ? "RouteListView.batchEnableAutoActivate" : "RouteListView.batchDisableAutoActivate")
    }

    @MainActor
    private func performBatch(activate: Bool) async {
        isBatchOperating = true
        defer { isBatchOperating = false }
        let result = activate ? await routerService.activateRoutes(groupRoutes, allRules: allRoutes) : await routerService.deactivateRoutes(groupRoutes, allRules: allRoutes)
        modelContext.saveOrLog(operation: activate ? "RouteListView.batchActivate" : "RouteListView.batchDeactivate")
        RouteHealthInspector.shared.updateTrackedRules(allRoutes)
        if result.hasFailures && routerService.smAppServiceRecoveryState == nil {
            batchErrorMessage = result.failures.map { "\($0.rule.cidrNotation): \($0.error)" }.joined(separator: "\n")
        }
    }

    private func performDelete(_ rule: RouteRule) {
        Task {
            if rule.isActive {
                try? await routerService.deactivateRoute(rule, allRules: allRoutes)
                rule.isActive = false
            }
            for group in rule.groups { group.routes.removeAll { $0.id == rule.id } }
            modelContext.delete(rule)
            modelContext.saveOrLog(operation: "RouteListView.performDelete")
            RouteHealthInspector.shared.updateTrackedRules(allRoutes)
        }
    }

    private func performAutoReinstall() {
        Task {
            do {
                try await routerService.autoReinstallSMAppServiceHelper()
                routerService.clearSMAppServiceRecoveryState()
            } catch let error as RouterError {
                activationError = error; showActivationError = true
            } catch {
                activationError = .helperRecoveryFailed("\(String(localized: "route.list.recovery.alert.failure")) \(error.localizedDescription)")
                showActivationError = true
            }
        }
    }
}
