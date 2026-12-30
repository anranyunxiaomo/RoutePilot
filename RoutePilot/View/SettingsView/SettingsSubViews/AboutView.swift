//
//  AboutView.swift
//  RoutePilot
//

import Foundation
import SwiftUI

/// 应用版本号便捷读取
enum AppVersion {
    nonisolated static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    nonisolated static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "101"
    }
}

struct AboutView: View {
    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 36)

            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.10), radius: 8, y: 3)

            VStack(spacing: 5) {
                Text("静态路由助手")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(RouterTheme.inkPrimary)
                Text("版本 \(AppVersion.current) (\(AppVersion.build))")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(RouterTheme.inkSecondary)
            }

            Text("macOS 双场景企业内网定向接入中枢，纯内核直连与定向跳板零干扰共存。")
                .font(.system(size: 12))
                .foregroundStyle(RouterTheme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)

            HStack(spacing: 6) {
                metaBadge("macOS 14+")
                metaBadge("Pure Swift")
                metaBadge("com.anran.routepilot")
            }
            .padding(.top, 2)

            Spacer(minLength: 36)
        }
        .frame(maxWidth: .infinity, minHeight: 400)
        .padding(.horizontal, 24)
    }

    private func metaBadge(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(RouterTheme.inkSecondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(RouterTheme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
