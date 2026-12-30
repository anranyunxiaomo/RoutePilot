//
//  GroupSheets.swift
//  StaticRouteHelper
//

import SwiftUI
import SwiftData

// MARK: - AddGroupSheet

@available(macOS 14, *)
struct AddGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var persistenceAlert: PersistenceAlertController
    @Query(sort: \RouteGroup.sortOrder) private var groups: [RouteGroup]

    @State private var name = ""
    @State private var iconName = "folder"
    private var isValid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }

    private let availableIcons = [
        ("folder", "文件夹"),
        ("network", "网络"),
        ("lock.shield", "安全"),
        ("house", "家"),
        ("building.2", "办公"),
        ("server.rack", "服务器"),
        ("cloud", "云"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "group.add.title"))
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "group.add.name.label"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("例如：Office VPN", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if isValid { save() } }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "group.add.icon.label"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                LiquidGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(availableIcons, id: \.0) { (icon, _) in
                            let selected = (iconName == icon)
                            Button {
                                withAnimation(RouterTheme.fluidSpring) { iconName = icon }
                            } label: {
                                Image(systemName: icon)
                                    .font(.system(size: 14.5, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? RouterTheme.skyInk : RouterTheme.inkSecondary)
                                    .frame(width: 34, height: 34)
                                    .liquidGlassCapsule(softTint: selected ? RouterTheme.opticalBlue : nil, interactive: true)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Spacer()
                    Button(String(localized: "group.add.button.cancel")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(LiquidGlassButtonStyle(compact: true))
                    Button(String(localized: "group.add.button.add")) { save() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true))
                        .disabled(!isValid)
                }
            }
        }
        .frame(width: 310)
        .padding(20)
        .background(ArchitecturalGridBackdrop())
        .persistenceFailureAlert(persistenceAlert)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let newGroup = RouteGroup(
            name: trimmed,
            iconName: iconName,
            sortOrder: groups.count
        )
        modelContext.insert(newGroup)
        // 保存失败时保留编辑界面并弹窗提示
        guard persistenceAlert.save(modelContext, operation: "AddGroupSheet") else { return }
        dismiss()
    }
}

// MARK: - AssignGroupsSheet

@available(macOS 14, *)
struct AssignGroupsSheet: View {
    let rule: RouteRule
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var persistenceAlert: PersistenceAlertController
    @Query(sort: \RouteGroup.sortOrder) private var allGroups: [RouteGroup]

    @State private var selectedGroupIDs: Set<UUID> = []
    @State private var newGroupName: String = ""

    private var canCreateGroup: Bool {
        !newGroupName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    init(rule: RouteRule) {
        self.rule = rule
        // selectedGroupIDs is populated in onAppear / task
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "group.assign.title"))
                .font(.headline)

            HStack(spacing: 8) {
                TextField(String(localized: "group.assign.create.placeholder"), text: $newGroupName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { createGroupInline() }
                Button(String(localized: "group.assign.create.button")) {
                    createGroupInline()
                }
                .buttonStyle(LiquidGlassButtonStyle(compact: true))
                .disabled(!canCreateGroup)
            }

            if allGroups.isEmpty {
                Text(String(localized: "group.assign.empty"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                List(allGroups) { group in
                    Button {
                        if selectedGroupIDs.contains(group.id) {
                            selectedGroupIDs.remove(group.id)
                        } else {
                            selectedGroupIDs.insert(group.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selectedGroupIDs.contains(group.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selectedGroupIDs.contains(group.id) ? RouterTheme.accent : Color.secondary)
                            Image(systemName: group.iconName ?? "folder")
                                .foregroundStyle(.secondary)
                            Text(group.name)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
                .frame(minHeight: 120, maxHeight: 260)
            }

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Spacer()
                    Button(String(localized: "group.assign.button.cancel")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(LiquidGlassButtonStyle(compact: true))
                    Button(String(localized: "group.assign.button.save")) { save() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true))
                        .disabled(allGroups.isEmpty && !canCreateGroup)
                }
            }
        }
        .padding(20)
        .frame(width: 350)
        .background(ArchitecturalGridBackdrop())
        .persistenceFailureAlert(persistenceAlert)
        .task {
            // Pre-select current groups
            selectedGroupIDs = Set(rule.groups.map(\.id))
        }
    }

    private func createGroupInline() {
        let trimmed = newGroupName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let nextOrder = (allGroups.map(\.sortOrder).max() ?? -1) + 1
        let group = RouteGroup(name: trimmed, iconName: "folder", sortOrder: nextOrder)
        modelContext.insert(group)
        guard persistenceAlert.save(modelContext, operation: "AssignGroupsSheet.createGroup") else { return }
        selectedGroupIDs.insert(group.id)
        newGroupName = ""
    }

    private func save() {
        if canCreateGroup {
            createGroupInline()
        }
        // Clear existing associations from both sides
        for group in rule.groups {
            group.routes.removeAll { $0.id == rule.id }
        }
        rule.groups.removeAll()

        // Re-establish selected associations
        for group in allGroups where selectedGroupIDs.contains(group.id) {
            rule.groups.append(group)
            if !group.routes.contains(where: { $0.id == rule.id }) {
                group.routes.append(rule)
            }
        }

        guard persistenceAlert.save(modelContext, operation: "AssignGroupsSheet") else { return }
        dismiss()
    }
}

// MARK: - RenameGroupSheet

@available(macOS 14, *)
struct RenameGroupSheet: View {
    let group: RouteGroup
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var persistenceAlert: PersistenceAlertController
    @State private var name: String

    init(group: RouteGroup) {
        self.group = group
        _name = State(initialValue: group.name)
    }

    private var isValid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
    private var hasChanged: Bool { name.trimmingCharacters(in: .whitespaces) != group.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "group.rename.title"))
                .font(.headline)

            TextField(String(localized: "group.rename.field.placeholder"), text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if isValid { save() } }

            LiquidGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Spacer()
                    Button(String(localized: "group.rename.button.cancel")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(LiquidGlassButtonStyle(compact: true))
                    Button(String(localized: "group.rename.button.save")) { save() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true))
                        .disabled(!isValid || !hasChanged)
                }
            }
        }
        .padding(20)
        .frame(width: 300)
        .background(ArchitecturalGridBackdrop())
        .persistenceFailureAlert(persistenceAlert)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        group.name = trimmed
        guard persistenceAlert.save(modelContext, operation: "RenameGroupSheet") else { return }
        dismiss()
    }
}
