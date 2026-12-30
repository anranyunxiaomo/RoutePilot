//
//  SettingsView.swift
//  RoutePilot
//
//  OrbStack × macOS 原生双栏设置窗口（左侧 156pt 紧凑导航 + 右侧 Apple Inset Grouped 表单）。
//

import Foundation
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable, Equatable {
    case general
    case helperAndData
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用"
        case .helperAndData: return "助手与备份"
        case .about: return "关于"
        }
    }

    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .helperAndData: return "checkmark.shield"
        case .about: return "info.circle"
        }
    }
}

struct SettingsView: View {
    @State private var selection: SettingsPane = .general
    @State private var hoveredPane: SettingsPane? = nil

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(SettingsPane.allCases) { pane in
                    let isSelected = (selection == pane)
                    let isHovered = (hoveredPane == pane && !isSelected)
                    Button {
                        withAnimation(RouterTheme.fluidSpring) { selection = pane }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: pane.icon)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? RouterTheme.skyInk : RouterTheme.inkSecondary)
                                .frame(width: 18)
                            Text(pane.title)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? RouterTheme.skyInk : RouterTheme.inkPrimary)
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(RouterTheme.opticalBlue.opacity(0.12))
                            } else if isHovered {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(RouterTheme.surface.opacity(0.8))
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovered in hoveredPane = hovered ? pane : (hoveredPane == pane ? nil : hoveredPane) }
                }
                Spacer()
                Text("v\(AppVersion.current)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(RouterTheme.inkTertiary)
                    .padding(.horizontal, 10).padding(.bottom, 4)
            }
            .padding(.horizontal, 10).padding(.vertical, 14)
            .frame(width: 156, alignment: .topLeading)
            .background(RouterTheme.stageHeader)

            Rectangle().fill(RouterTheme.hairlineBorder).frame(width: 0.5)

            ScrollView {
                Group {
                    switch selection {
                    case .general:
                        GeneralSettingsView(pane: .general)
                    case .helperAndData:
                        GeneralSettingsView(pane: .helperAndData)
                    case .about:
                        AboutView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RouterTheme.canvasBackground)
        }
        .frame(width: 640, height: 440)
        .tint(RouterTheme.accent)
    }
}
