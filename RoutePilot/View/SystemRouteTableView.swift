//
//  SystemRouteTableView.swift
//  StaticRouteHelper
//
//  纯正 Apple macOS 原生 Table (NSTableView) + Window Toolbar 系统内核路由表视图。
//

import SwiftUI
import SwiftData

struct SystemRouteTableView: View {
    var body: some View {
        if #available(macOS 14, *) {
            SystemRouteTableView14()
        } else {
            LegacySystemRouteTableView()
        }
    }
}

// MARK: - macOS 14+ Native Table View

@available(macOS 14, *)
private struct SystemRouteTableView14: View {
    @EnvironmentObject private var routerService: RouterService
    @ObservedObject private var serviceManager = NetworkServiceManager.shared
    @Query private var userRoutes: [RouteRule]

    @State private var searchText = ""
    @AppStorage("systemRouteTable.showOnlyMyRoutes") private var showOnlyMyRoutes: Bool = false
    @State private var isRefreshing = false

    private var filteredRoutes: [SystemRouteEntry] {
        if searchText.isEmpty { return routerService.systemRoutes }
        let lower = searchText.lowercased()
        return routerService.systemRoutes.filter { entry in
            let alias = serviceManager.shortAlias(forBSDDevice: entry.networkInterface)?.lowercased() ?? ""
            return entry.destination.lowercased().contains(lower)
                || entry.gateway.lowercased().contains(lower)
                || entry.networkInterface.lowercased().contains(lower)
                || alias.contains(lower)
        }
    }

    private func isUserManaged(_ entry: SystemRouteEntry) -> Bool {
        let normalizedDest = normalizeIPv4Destination(entry.destination)
        if ProxyTunnelCoordinator.isManagedTunPeerGateway(entry.gateway) {
            return true
        }
        return userRoutes.contains { rule in
            !rule.isProxyRule && rule.network == normalizedDest && rule.gateway == entry.gateway
        }
    }

    private func interfaceDisplay(_ bsd: String) -> String {
        guard !bsd.isEmpty else { return "—" }
        if bsd.hasPrefix("utun88") || bsd.hasPrefix("utun89") || bsd.hasPrefix("utun9") {
            return "\(bsd) (TUN 透明路由)"
        }
        if let alias = serviceManager.shortAlias(forBSDDevice: bsd), alias != bsd {
            return "\(bsd) (\(alias))"
        }
        return bsd
    }

    private enum ScopeFilter: String, CaseIterable, Identifiable {
        case all
        case managedOnly
        var id: String { rawValue }
        var label: String { self == .all ? "全部内核路由" : "仅本应用受管" }
    }

    var body: some View {
        let mine = filteredRoutes.filter(isUserManaged)
        let displayed = showOnlyMyRoutes ? mine : filteredRoutes
        let scopeBinding = Binding<ScopeFilter>(
            get: { showOnlyMyRoutes ? .managedOnly : .all },
            set: { showOnlyMyRoutes = ($0 == .managedOnly) }
        )

        VStack(spacing: 0) {
            WorkspacePageHeader(
                kicker: "KERNEL ROUTING TABLE",
                title: String(localized: "system.route.title"),
                subtitle: "\(routerService.systemRoutes.count) 条内核路由 · \(mine.count) 条受管",
                searchText: $searchText,
                searchPlaceholder: "搜索目标、网关或网卡"
            )

            DinggaoStageCard(cornerRadius: 18) {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        SegmentedCapsulePicker(items: ScopeFilter.allCases, selection: scopeBinding, title: \.label)
                        Text("显示 \(displayed.count) 条")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(RouterTheme.inkSecondary)
                        Spacer()
                        ExplicitActionChip(
                            title: isRefreshing ? "正在刷新…" : "刷新路由表",
                            icon: "arrow.clockwise",
                            style: .prominent,
                            compact: true
                        ) {
                            Task { await performRefresh() }
                        }
                        .disabled(isRefreshing)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                    Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)

                    HStack(spacing: 12) {
                        Text("目标网络 (Destination)").frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                        Text("下一跳网关 (Gateway)").frame(width: 175, alignment: .leading)
                        Text("出口接口与网卡业务").frame(width: 195, alignment: .leading)
                        Text("标志 (Flags)").frame(width: 88, alignment: .leading)
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(RouterTheme.inkTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            } content: {
                if displayed.isEmpty {
                    ContentUnavailableView(
                        showOnlyMyRoutes ? "暂无受管路由" : "未找到匹配的路由条目",
                        systemImage: "network",
                        description: Text(showOnlyMyRoutes ? "激活任意静态路由或透明代理规则后即可在此查看。" : "请尝试调整搜索词或点击上方「刷新路由表」。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(displayed.enumerated()), id: \.element.id) { idx, entry in
                                let managed = isUserManaged(entry)
                                HStack(spacing: 12) {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(managed ? RouterTheme.skyAccent : Color.clear)
                                            .frame(width: 6, height: 6)
                                        Text(entry.destination)
                                            .font(.system(size: 12, weight: managed ? .semibold : .regular, design: .monospaced))
                                            .foregroundStyle(RouterTheme.inkPrimary)
                                            .lineLimit(1)
                                    }
                                    .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

                                    Text(entry.gateway)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(RouterTheme.inkSecondary)
                                        .lineLimit(1)
                                        .frame(width: 175, alignment: .leading)

                                    Text(interfaceDisplay(entry.networkInterface))
                                        .font(.system(size: 11.5, weight: managed ? .medium : .regular, design: .monospaced))
                                        .foregroundStyle(managed ? RouterTheme.skyInk : RouterTheme.inkPrimary)
                                        .lineLimit(1)
                                        .frame(width: 195, alignment: .leading)

                                    Text(entry.flags)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(RouterTheme.inkTertiary)
                                        .lineLimit(1)
                                        .frame(width: 88, alignment: .leading)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(managed ? RouterTheme.skySoft.opacity(0.35) : Color.clear)

                                if idx < displayed.count - 1 {
                                    Rectangle()
                                        .fill(RouterTheme.hairlineBorder)
                                        .frame(height: 0.75)
                                        .padding(.leading, 16)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task {
            if routerService.systemRoutes.isEmpty {
                await performRefresh()
            }
        }
    }

    @MainActor
    private func performRefresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        await routerService.refreshSystemRoutes()
    }
}

// MARK: - Legacy Fallback (macOS 12–13)

private struct LegacySystemRouteTableView: View {
    @EnvironmentObject private var routerService: RouterService

    var body: some View {
        List(routerService.systemRoutes) { entry in
            HStack {
                Text(entry.destination).font(.body.monospaced())
                Spacer()
                Text(entry.gateway).font(.callout.monospaced()).foregroundStyle(.secondary)
                Text(entry.networkInterface).font(.caption.monospaced())
            }
        }
        .navigationTitle(String(localized: "system.route.title"))
        .task {
            if routerService.systemRoutes.isEmpty {
                await routerService.refreshSystemRoutes()
            }
        }
    }
}
