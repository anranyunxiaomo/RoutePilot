//
//  MainWindow.swift
//  StaticRouteHelper
//

import SwiftUI

// MARK: - Sidebar Selection (macOS 14+)

@available(macOS 14, *)
enum SidebarItem: Hashable {
    case allRoutes
    case group(RouteGroup)
    case connectivityDiag
    case systemRoutes
}

// MARK: - MainWindow

struct MainWindow: View {
    @EnvironmentObject private var routerService: RouterService

    var body: some View {
        MainWindow14()
            .tint(RouterTheme.accent)
    }
}

// MARK: - macOS 14+ Main Window

@available(macOS 14, *)
struct MainWindow14: View {
    @EnvironmentObject private var routerService: RouterService
    @State private var selection: SidebarItem? = .allRoutes
    @State private var pendingDiagTarget: String? = nil

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(min: 204, ideal: 224, max: 268)
        } detail: {
            detail(for: selection)
                .frame(minWidth: 580)
                .background(RouterTheme.canvasBackground.ignoresSafeArea())
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .frame(minWidth: 920, minHeight: 600)
        .onReceive(NotificationCenter.default.publisher(for: .navigateToConnectivityDiag)) { note in
            if let target = note.object as? String, !target.isEmpty {
                pendingDiagTarget = target
            }
            withAnimation(RouterTheme.fluidSpring) {
                selection = .connectivityDiag
            }
        }
    }

    @ViewBuilder
    private func detail(for item: SidebarItem?) -> some View {
        VStack(spacing: 0) {
            helperBanner
            switch item {
            case .allRoutes, .none:
                RouteListView(group: nil)
            case .group(let group):
                RouteListView(group: group)
            case .connectivityDiag:
                ConnectivityDiagView(pendingTarget: $pendingDiagTarget)
            case .systemRoutes:
                SystemRouteTableView()
            }
        }
    }

    /// Priority-ordered banner:
    /// 1) pending activation, 2) not installed-like states, 3) bless upgrade info.
    @ViewBuilder
    private var helperBanner: some View {
        if routerService.helperNeedsLWCRRepair {
            StatusBanner(style: .warning, message: "helper.banner.lwcr_repair.message") {
                Button(String(localized: "helper.banner.lwcr_repair.button")) {
                    Task {
                        try? await routerService.autoReinstallSMAppServiceHelper()
                    }
                }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true))
                .disabled(routerService.isAutoReinstallInProgress)
            }
        } else if routerService.helperStatus == .pendingActivation {
            // Priority 1: installed but background switch is off — needs user approval
            StatusBanner(style: .warning, message: "helper.banner.pending_approval.message") {
                SettingsNavigator.Entry {
                    Text(String(localized: "helper.banner.goto_settings"))
                }
            }
        } else if routerService.helperStatus != .installed {
            // Priority 2: helper not installed / needs upgrade / not compatible
            StatusBanner(style: .warning, message: "helper.banner.message") {
                SettingsNavigator.Entry {
                    Text(String(localized: "helper.banner.goto_settings"))
                }
            }
        } else if routerService.helperManager.activeMethod == .smJobBless {
            // Priority 3 (macOS 14+ only): installed via bless, modern method available
            StatusBanner(style: .info, message: "helper.banner.bless_upgrade.message") {
                SettingsNavigator.Entry {
                    Text(String(localized: "helper.banner.goto_settings"))
                }
            }
        }
    }
}


