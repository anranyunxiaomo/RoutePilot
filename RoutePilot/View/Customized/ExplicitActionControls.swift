//
//  ExplicitActionControls.swift
//  StaticRouteHelper
//
//  Liquid Glass 全局显式交互控件库：自定义玻璃 Popover 下拉菜单、Tinted 亮蓝果冻主按钮、液态水滴搜索输入域。
//

import SwiftUI

/// OrbStack 原生极净系统画布（彻底移除网格线与光晕，原生自适应 macOS 浅色/深色）
struct ArchitecturalGridBackdrop: View {
    var body: some View {
        RouterTheme.canvasBackground
            .ignoresSafeArea()
    }
}

/// 原生 GlassEffectContainer 跨版本封装：使同一行玻璃控件支持邻近液滴融合（Smooth-Union）
struct LiquidGlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content
    var body: some View {
        if #available(macOS 26.0, *) { GlassEffectContainer(spacing: spacing) { content() } } else { content() }
    }
}

/// 自定义 Liquid Glass 下拉动作项数据模型
@available(macOS 14, *)
struct GlassMenuAction: Identifiable {
    let id = UUID()
    let title: String
    let icon: String?
    let isDestructive: Bool
    let isDisabled: Bool
    let isDivider: Bool
    let action: () -> Void

    static func item(_ title: String, icon: String? = nil, destructive: Bool = false, disabled: Bool = false, action: @escaping () -> Void) -> GlassMenuAction {
        GlassMenuAction(title: title, icon: icon, isDestructive: destructive, isDisabled: disabled, isDivider: false, action: action)
    }

    static var divider: GlassMenuAction {
        GlassMenuAction(title: "", icon: nil, isDestructive: false, isDisabled: true, isDivider: true, action: {})
    }
}

/// 自定义 Liquid Glass 下拉单选器（点击弹出玻璃 Popover 面板，彻底替代传统系统灰菜单）
@available(macOS 14, *)
struct ExplicitDropdownPicker<Option: Identifiable & Equatable>: View {
    let prefix: String
    let icon: String?
    let options: [Option]
    @Binding var selection: Option
    let isFiltered: Bool
    let optionTitle: (Option) -> String

    @State private var isPresented = false
    @State private var hoveredID: Option.ID? = nil

    init(prefix: String, icon: String? = nil, options: [Option], selection: Binding<Option>, isFiltered: Bool = false, optionTitle: @escaping (Option) -> String) {
        self.prefix = prefix; self.icon = icon; self.options = options; self._selection = selection; self.isFiltered = isFiltered; self.optionTitle = optionTitle
    }

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(isFiltered ? RouterTheme.skyInk : RouterTheme.inkSecondary)
                }
                if !prefix.isEmpty {
                    Text("\(prefix):").font(.system(size: 11, weight: .regular)).foregroundStyle(isFiltered ? RouterTheme.skyInk.opacity(0.85) : RouterTheme.inkSecondary)
                }
                Text(optionTitle(selection)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(isFiltered ? RouterTheme.skyInk : RouterTheme.inkPrimary).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(isFiltered ? RouterTheme.skyInk : RouterTheme.inkTertiary)
                    .rotationEffect(.degrees(isPresented ? 180 : 0))
                    .animation(RouterTheme.fluidSpring, value: isPresented)
            }
            .padding(.horizontal, 11.5).padding(.vertical, 6)
            .liquidGlassCapsule(softTint: isFiltered ? RouterTheme.opticalBlue : nil, interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(InteractiveCardButtonStyle(cornerRadius: 999))
        .fixedSize()
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(options) { item in
                    let isSelected = (item == selection)
                    let isHov = (hoveredID == item.id)
                    Button {
                        withAnimation(RouterTheme.fluidSpring) { selection = item }
                        isPresented = false
                    } label: {
                        HStack(spacing: 8) {
                            Text(optionTitle(item))
                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? RouterTheme.skyInk : RouterTheme.inkPrimary)
                            Spacer(minLength: 16)
                            if isSelected {
                                Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(RouterTheme.opticalBlue)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6.5)
                        .background((isSelected ? RouterTheme.skySoft : (isHov ? RouterTheme.surface : .clear)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveredID = $0 ? item.id : (hoveredID == item.id ? nil : hoveredID) }
                }
            }
            .padding(7)
            .frame(minWidth: 148)
        }
    }
}

/// 自定义 Liquid Glass 动作下拉按钮（点击弹出玻璃 Popover 动作列表）
@available(macOS 14, *)
struct ExplicitActionMenuButton: View {
    let title: String
    let icon: String
    let compact: Bool
    let actions: [GlassMenuAction]

    @State private var isPresented = false
    @State private var hoveredID: UUID? = nil

    init(title: String, icon: String, compact: Bool = false, actions: [GlassMenuAction]) {
        self.title = title; self.icon = icon; self.compact = compact; self.actions = actions
    }

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: compact ? 10.5 : 11, weight: .semibold)).foregroundStyle(RouterTheme.inkSecondary)
                if !title.isEmpty {
                    Text(title).font(.system(size: compact ? 11 : 11.5, weight: .medium)).foregroundStyle(RouterTheme.inkPrimary).lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold)).foregroundStyle(RouterTheme.inkTertiary)
                    .rotationEffect(.degrees(isPresented ? 180 : 0))
                    .animation(RouterTheme.fluidSpring, value: isPresented)
            }
            .padding(.horizontal, compact ? 9 : 11.5).padding(.vertical, compact ? 4.5 : 6)
            .liquidGlassCapsule(interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(InteractiveCardButtonStyle(cornerRadius: 999))
        .fixedSize()
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(actions) { item in
                    if item.isDivider {
                        Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75).padding(.vertical, 3)
                    } else {
                        let isHov = (hoveredID == item.id && !item.isDisabled)
                        Button {
                            isPresented = false
                            item.action()
                        } label: {
                            HStack(spacing: 8) {
                                if let ico = item.icon {
                                    Image(systemName: ico).font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(item.isDestructive ? RouterTheme.danger : RouterTheme.inkSecondary).frame(width: 14)
                                }
                                Text(item.title).font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(item.isDestructive ? RouterTheme.danger : RouterTheme.inkPrimary)
                                Spacer(minLength: 10)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6.5)
                            .background(isHov ? (item.isDestructive ? RouterTheme.dangerSoft : RouterTheme.surface) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .opacity(item.isDisabled ? 0.42 : 1.0)
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(item.isDisabled)
                        .onHover { hoveredID = $0 ? item.id : (hoveredID == item.id ? nil : hoveredID) }
                    }
                }
            }
            .padding(7)
            .frame(minWidth: 168)
        }
    }
}

/// 显式带图标与中文文字的 Liquid Glass 胶囊按钮
@available(macOS 14, *)
struct ExplicitActionChip: View {
    enum Style { case neutral, active(Color), prominent, danger }

    let title: String; let icon: String; var style: Style = .neutral; var compact: Bool = false; let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 4 : 5) {
                Image(systemName: icon).font(.system(size: compact ? 10 : 11, weight: .semibold))
                Text(title).font(.system(size: compact ? 11 : 11.5, weight: isProminent ? .semibold : .medium)).lineLimit(1)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, compact ? 10.5 : 13).padding(.vertical, compact ? 5 : 6)
            .liquidGlassCapsule(tint: prominentTint, softTint: softChipTint, interactive: isEnabled)
            .opacity(isEnabled ? 1.0 : 0.45)
            .contentShape(Capsule())
        }
        .buttonStyle(InteractiveCardButtonStyle(cornerRadius: 999))
        .fixedSize()
    }

    private var isProminent: Bool { if case .prominent = style { return true }; return false }
    private var foregroundColor: Color {
        switch style {
        case .neutral: return RouterTheme.inkPrimary
        case .active(let tint): return tint == RouterTheme.accent || tint == RouterTheme.skyAccent ? RouterTheme.skyInk : tint
        case .prominent: return .white
        case .danger: return RouterTheme.danger
        }
    }
    private var prominentTint: Color? { if case .prominent = style { return RouterTheme.opticalBlue }; return nil }
    private var softChipTint: Color? {
        switch style {
        case .active(let tint): return tint
        case .danger: return RouterTheme.danger
        default: return nil
        }
    }
}

/// 仿 liquidglass.onemorethink.dev 的液态输入域：有内容时右侧水滴清除按钮平滑分离，清空后融回主体
@available(macOS 14, *)
struct LiquidGlassSearchInput: View {
    let icon: String; let placeholder: String; @Binding var text: String; let onSubmit: () -> Void
    @Namespace private var dropNS

    var body: some View {
        LiquidGlassGroup(spacing: 8) {
            HStack(spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(RouterTheme.inkTertiary)
                    TextField(placeholder, text: $text).textFieldStyle(.plain).font(.system(size: 13, design: .monospaced)).onSubmit(onSubmit)
                }
                .padding(.horizontal, 13).padding(.vertical, 7.5)
                .liquidGlassCapsule(interactive: true)
                .compatGlassID("inputBody", in: dropNS)

                if !text.isEmpty {
                    Button { withAnimation(RouterTheme.fluidSpring) { text = "" } } label: {
                        Image(systemName: "xmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(RouterTheme.inkSecondary)
                            .frame(width: 30, height: 30).liquidGlassCapsule(interactive: true).contentShape(Circle())
                    }
                    .buttonStyle(.plain).compatGlassID("clearDrop", in: dropNS)
                    .transition(.scale(scale: 0.6).combined(with: .opacity)).help("清空输入")
                }
            }
        }
    }
}
