//
//  ButtonStyle.swift
//  Static Router
//
//  Dinggao 骨架 × Liquid Glass 光学控件系统（macOS 26/27 原生 .glassEffect，macOS 14-25 优雅回退）。
//

import AppKit
import Foundation
import SwiftUI

enum RouterTheme {
    private static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat), alpha: CGFloat = 1.0) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: alpha)
        })
    }

    // MARK: - OrbStack Native Minimalist Surfaces (Light/Dark Adaptive)
    static let canvasBackground = dynamic(light: (0.969, 0.973, 0.980), dark: (0.086, 0.086, 0.094))
    static let surface = dynamic(light: (0.937, 0.941, 0.953), dark: (0.141, 0.145, 0.161))
    static let stageHeader = dynamic(light: (0.984, 0.986, 0.992), dark: (0.110, 0.114, 0.129))
    static let cardSurface = dynamic(light: (1.0, 1.0, 1.0), dark: (0.118, 0.122, 0.133))
    static let gridLine = Color.clear

    static let inkPrimary = Color.primary
    static let inkSecondary = Color.secondary
    static let inkTertiary = dynamic(light: (0.48, 0.50, 0.54), dark: (0.52, 0.54, 0.59))

    static let opticalBlue = Color(red: 0.08, green: 0.48, blue: 0.98)
    static let skyAccent = Color(red: 0.220, green: 0.741, blue: 0.973)
    static let skyGlow = Color(red: 0.490, green: 0.827, blue: 0.988)
    static let skySoft = dynamic(light: (0.915, 0.962, 1.0), dark: (0.085, 0.180, 0.285))
    static let skyInk = dynamic(light: (0.025, 0.375, 0.790), dark: (0.490, 0.827, 0.988))

    static let hairlineBorder = dynamic(light: (0.0, 0.0, 0.0), dark: (1.0, 1.0, 1.0), alpha: 0.075)
    static let hairlineHover = dynamic(light: (0.0, 0.0, 0.0), dark: (1.0, 1.0, 1.0), alpha: 0.17)

    // MARK: - Semantic Tokens
    static let accent = opticalBlue
    static let accentSoft = skySoft
    static let indigo = Color(red: 0.36, green: 0.35, blue: 0.94)
    static let indigoSoft = indigo.opacity(0.12)
    static let teal = Color(red: 0.05, green: 0.63, blue: 0.60)
    static let tealSoft = teal.opacity(0.12)
    static let success = Color(red: 0.11, green: 0.66, blue: 0.41)
    static let successSoft = success.opacity(0.12)
    static let warning = Color(red: 0.92, green: 0.56, blue: 0.08)
    static let warningSoft = warning.opacity(0.12)
    static let danger = Color(red: 0.88, green: 0.24, blue: 0.22)
    static let dangerSoft = danger.opacity(0.12)
    static let subtleFill = surface
    static let subtleBorder = hairlineBorder
    static let strongerBorder = hairlineHover
    static let fluidSpring = Animation.spring(response: 0.26, dampingFraction: 0.86)

    static func channelColor(_ channel: String) -> Color {
        switch channel {
        case "proxy": return indigo
        case "tun": return teal
        default: return opticalBlue
        }
    }
}

/// Dinggao 双层建筑微标区块头（等宽大写微标 + 紧凑中文主标题）
struct DinggaoSectionKicker<Trailing: View>: View {
    let kicker: String; let title: String
    @ViewBuilder let trailing: () -> Trailing
    init(_ kicker: String, title: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.kicker = kicker; self.title = title; self.trailing = trailing
    }
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(RouterTheme.inkPrimary)
            Spacer(minLength: 8)
            trailing()
        }
    }
}

extension DinggaoSectionKicker where Trailing == EmptyView {
    init(_ kicker: String, title: String) { self.init(kicker, title: title) { EmptyView() } }
}

/// 原生极净单层工作台容器（12pt 连续圆角 + 0.5pt 发丝边框，去除双层套娃框与重阴影）
struct DinggaoStageCard<Header: View, Content: View>: View {
    var cornerRadius: CGFloat = 12
    @ViewBuilder let header: () -> Header; @ViewBuilder let content: () -> Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        VStack(spacing: 0) {
            header().background(RouterTheme.stageHeader)
            Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.5)
            content()
        }
        .background(RouterTheme.cardSurface)
        .clipShape(shape)
        .overlay(shape.stroke(RouterTheme.hairlineBorder, lineWidth: 0.6))
        .shadow(color: Color.black.opacity(0.025), radius: 4, x: 0, y: 1)
    }
}

/// 连续超椭圆图标徽章
struct SquircleIconBadge: View {
    let systemName: String; let tint: Color
    var secondaryTint: Color? = nil; var filled: Bool = false; var size: CGFloat = 38; var iconSize: CGFloat = 16
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        ZStack {
            if filled {
                shape.fill(LinearGradient(colors: [tint, secondaryTint ?? tint.opacity(0.82)], startPoint: .topLeading, endPoint: .bottomTrailing))
            } else {
                shape.fill(tint.opacity(0.11)).overlay(shape.stroke(tint.opacity(0.24), lineWidth: 0.7))
            }
            Image(systemName: systemName).font(.system(size: iconSize, weight: .semibold)).foregroundStyle(filled ? Color.white : tint)
        }
        .frame(width: size, height: size)
    }
}

extension View {
    /// 原生 Liquid Glass 胶囊控件材质：
    /// - `tint`: 仅用于实色高饱和主按钮（白字）；`softTint`: 用于浅底深色/彩色字的选中态，避免系统 .glassEffect(.tint) 强制将文字翻白
    @ViewBuilder
    func liquidGlassCapsule(tint: Color? = nil, softTint: Color? = nil, clear: Bool = false, interactive: Bool = true) -> some View {
        if #available(macOS 26.0, *) {
            let base: Glass = clear ? .clear : .regular
            let styled: Glass = tint.map { interactive ? base.tint($0).interactive() : base.tint($0) } ?? (interactive ? base.interactive() : base)
            self
                .background { if let softTint { Capsule().fill(softTint.opacity(0.13)) } }
                .glassEffect(styled, in: .capsule)
                .overlay { if let softTint { Capsule().stroke(softTint.opacity(0.32), lineWidth: 0.85) } }
        } else {
            self.background { ZStack { Capsule().fill(.ultraThinMaterial); if let c = tint ?? softTint { Capsule().fill(c.opacity(tint != nil ? 0.28 : 0.14)) } } }
                .overlay(Capsule().stroke(softTint != nil ? softTint!.opacity(0.36) : RouterTheme.hairlineBorder, lineWidth: 0.85))
                .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
        }
    }

    /// 原生 Liquid Glass 矩形浮岛材质（同上：`softTint` 保留浅底深字高对比）
    @ViewBuilder
    func liquidGlassSurface(cornerRadius: CGFloat = 16, clear: Bool = false, tint: Color? = nil, softTint: Color? = nil, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            let base: Glass = clear ? .clear : .regular
            let styled: Glass = tint.map { interactive ? base.tint($0).interactive() : base.tint($0) } ?? (interactive ? base.interactive() : base)
            self
                .background { if let softTint { shape.fill(softTint.opacity(0.11)) } }
                .glassEffect(styled, in: .rect(cornerRadius: cornerRadius))
                .overlay { if let softTint { shape.stroke(softTint.opacity(0.28), lineWidth: 0.85) } }
        } else {
            self.background { ZStack { shape.fill(.ultraThinMaterial); if let c = tint ?? softTint { shape.fill(c.opacity(0.12)) } } }
                .overlay(shape.stroke(softTint != nil ? softTint!.opacity(0.32) : RouterTheme.hairlineBorder, lineWidth: 0.85))
        }
    }

    @ViewBuilder
    func compatGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) { self.glassEffectID(id, in: namespace) } else { self }
    }

    /// 原生克制单层卡片表面
    func modernCardSurface(cornerRadius: CGFloat = 10, isActive: Bool = false, isHovered: Bool = false, activeColor: Color = RouterTheme.opticalBlue) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background {
                ZStack {
                    shape.fill(RouterTheme.cardSurface)
                    if isActive { shape.fill(activeColor.opacity(0.06)) } else if isHovered { shape.fill(RouterTheme.surface.opacity(0.55)) }
                }
            }
            .overlay(shape.stroke(isActive ? activeColor.opacity(0.75) : (isHovered ? RouterTheme.hairlineHover : RouterTheme.hairlineBorder), lineWidth: isActive ? 1.2 : 0.6))
    }

    @ViewBuilder
    func liquidGlassPod(cornerRadius: CGFloat = 14, interactive: Bool = false) -> some View {
        self.liquidGlassSurface(cornerRadius: cornerRadius, clear: true, interactive: interactive)
    }

    @ViewBuilder
    func cleanMenuIndicator() -> some View {
        if #available(macOS 13.0, *) { self.menuIndicator(.hidden) } else { self }
    }
}

/// 具备完整圆角热区与弹性物理回弹的按钮样式
struct InteractiveCardButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 12
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.978 : 1.0)
            .animation(RouterTheme.fluidSpring, value: configuration.isPressed)
    }
}

/// 全局统一 Liquid Glass 胶囊按钮样式（替换全仓旧版 .bordered / .borderedProminent）
struct LiquidGlassButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var destructive: Bool = false
    var compact: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color = prominent ? .white : (destructive ? RouterTheme.danger : RouterTheme.inkPrimary)
        configuration.label
            .font(.system(size: compact ? 11.5 : 12.5, weight: prominent ? .semibold : .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, compact ? 11 : 14).padding(.vertical, compact ? 5 : 6.5)
            .liquidGlassCapsule(tint: prominent ? RouterTheme.opticalBlue : nil, softTint: (!prominent && destructive) ? RouterTheme.danger : nil, interactive: isEnabled)
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .animation(RouterTheme.fluidSpring, value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// OrbStack 极净分段控制器（8pt 圆角 + 0.5pt 边框 + 高对比选中片）
struct SegmentedCapsulePicker<Item: Identifiable & Equatable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let selected = (selection == item)
                Button {
                    withAnimation(RouterTheme.fluidSpring) { selection = item }
                } label: {
                    Text(title(item))
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? RouterTheme.inkPrimary : RouterTheme.inkSecondary)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 11).padding(.vertical, 4.5)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(RouterTheme.cardSurface)
                                    .shadow(color: .black.opacity(0.06), radius: 2, y: 0.5)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(RouterTheme.hairlineBorder, lineWidth: 0.5))
    }
}

struct DefaultButtonStyle: ButtonStyle {
    private var type: DefaultButtonType
    @Binding var focus: Bool; @Binding var disable: Bool
    init(_ buttonType: DefaultButtonType, _ focus: Binding<Bool>) { self.type = buttonType; self._focus = focus; self._disable = .constant(false) }
    init(_ buttonType: DefaultButtonType, _ focus: Binding<Bool>, _ disable: Binding<Bool>) { self.type = buttonType; self._focus = focus; self._disable = disable }
    init(_ buttonType: DefaultButtonType, disable: Binding<Bool>) { self.type = buttonType; self._focus = .constant(true); self._disable = disable }
    init(type: DefaultButtonType) { self.type = type; self._focus = .constant(true); self._disable = .constant(false) }

    func makeBody(configuration: Configuration) -> some View {
        let tint: Color? = {
            guard !_disable.wrappedValue && focus else { return nil }
            switch type { case .buttonConfirm: return RouterTheme.opticalBlue; case .buttonDestory: return RouterTheme.danger; default: return nil }
        }()
        configuration.label
            .font(type.style == .bold ? .headline.bold() : (type.style == .small ? .footnote.monospacedDigit() : .body.weight(.medium)))
            .padding(.horizontal, type.style == .bold ? 16 : 10).padding(.vertical, type.style == .bold ? 6 : 4)
            .foregroundStyle(tint != nil ? Color.white : RouterTheme.inkPrimary)
            .liquidGlassCapsule(tint: tint, interactive: !_disable.wrappedValue)
            .opacity(_disable.wrappedValue ? 0.55 : 1.0).scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(RouterTheme.fluidSpring, value: configuration.isPressed)
    }

    enum DefaultButtonType {
        case buttonConfirm(_ style: ButtonStyle), buttonCancel(_ style: ButtonStyle), buttonDestory(_ style: ButtonStyle), buttonNeutral(_ style: ButtonStyle)
        var style: ButtonStyle { switch self { case .buttonConfirm(let s), .buttonCancel(let s), .buttonDestory(let s), .buttonNeutral(let s): return s } }
    }
    enum ButtonStyle { case normal, bold, thin, small }
}
