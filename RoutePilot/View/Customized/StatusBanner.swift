//
//  StatusBanner.swift
//  StaticRouteHelper
//
//  Generic status banner shown at the top of the main window detail area.
//  Replaces the previous HelperNotInstalledBanner with a reusable, style-parametric component.
//

import SwiftUI

// MARK: - BannerStyle

enum BannerStyle {
    /// Warning condition — yellow tint. Used for "helper not installed" states.
    case warning
    /// Informational — blue tint. Used for "better method available" suggestions.
    case info

    var backgroundColor: Color {
        switch self {
        case .warning: return RouterTheme.warning.opacity(0.14)
        case .info:    return RouterTheme.accentSoft
        }
    }

    var iconName: String {
        switch self {
        case .warning: return "exclamationmark.triangle.fill"
        case .info:    return "info.circle.fill"
        }
    }

    var iconColor: Color {
        switch self {
        case .warning: return RouterTheme.warning
        case .info:    return RouterTheme.accent
        }
    }
}

// MARK: - StatusBanner

/// Generic banner with a style-driven icon/background and an arbitrary action button.
/// Use the `@ViewBuilder actionButton` parameter to supply any button type so callers
/// control the navigation target.
struct StatusBanner<ActionButton: View>: View {
    let style: BannerStyle
    let message: LocalizedStringKey
    @ViewBuilder let actionButton: () -> ActionButton

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: style.iconName)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(style.iconColor)
            Text(message)
                .font(.callout.weight(.medium))
                .foregroundStyle(RouterTheme.inkPrimary)
            Spacer()
            actionButton()
                .font(.callout)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .liquidGlassSurface(cornerRadius: 14, clear: false, softTint: style.iconColor, interactive: false)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

// MARK: - WorkspacePageHeader

/// 全仓统一 Dinggao × Liquid Glass 通透页面顶栏（替代紧贴顶边的原生 navigationTitle / searchable）
@available(macOS 14, *)
struct WorkspacePageHeader<Trailing: View>: View {
    let kicker: String
    let title: String
    let subtitle: String
    var searchText: Binding<String>? = nil
    var searchPlaceholder: String = ""
    @ViewBuilder let trailing: () -> Trailing

    init(
        kicker: String,
        title: String,
        subtitle: String,
        searchText: Binding<String>? = nil,
        searchPlaceholder: String = "",
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.kicker = kicker
        self.title = title
        self.subtitle = subtitle
        self.searchText = searchText
        self.searchPlaceholder = searchPlaceholder
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(RouterTheme.inkPrimary)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(RouterTheme.inkSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            Spacer(minLength: 8)

            trailing()

            if let searchBinding = searchText {
                LiquidGlassSearchInput(
                    icon: "magnifyingglass",
                    placeholder: searchPlaceholder,
                    text: searchBinding,
                    onSubmit: {}
                )
                .frame(width: 268)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }
}

@available(macOS 14, *)
extension WorkspacePageHeader where Trailing == EmptyView {
    init(
        kicker: String,
        title: String,
        subtitle: String,
        searchText: Binding<String>? = nil,
        searchPlaceholder: String = ""
    ) {
        self.init(
            kicker: kicker,
            title: title,
            subtitle: subtitle,
            searchText: searchText,
            searchPlaceholder: searchPlaceholder
        ) { EmptyView() }
    }
}
