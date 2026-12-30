//
//  RouteConfigTransfer.swift
//  StaticRouteHelper
//
//  规则、分组与网卡业务别名的标准 JSON 导出备份与去重合并导入服务。
//

import AppKit
import Foundation
import SwiftData
import UniformTypeIdentifiers

struct RouteConfigBackup: Codable {
    let schemaVersion: Int
    let exportedAt: Date
    let serviceAliases: [String: String]
    let groups: [GroupDTO]
    let rules: [RuleDTO]

    struct GroupDTO: Codable {
        let name: String
        let iconName: String?
        let sortOrder: Int
    }

    struct RuleDTO: Codable {
        let ruleKindRaw: String
        let network: String
        let prefixLength: Int
        let gatewayTypeRaw: String
        let gateway: String
        let autoActivate: Bool
        let proxyService: String
        let proxyPort: Int
        let proxyProtocolsRaw: String
        let proxyTargets: String
        let groupNames: [String]
    }
}

@available(macOS 14, *)
enum RouteConfigTransfer {

    @MainActor
    static func exportViaSavePanel(context: ModelContext) -> String? {
        let rules = (try? context.fetch(FetchDescriptor<RouteRule>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let groups = (try? context.fetch(FetchDescriptor<RouteGroup>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let aliases = Dictionary(
            uniqueKeysWithValues: NetworkServiceManager.shared.profiles
                .filter { !$0.customAlias.isEmpty }
                .map { ($0.serviceName, $0.customAlias) }
        )

        let payload = RouteConfigBackup(
            schemaVersion: 1,
            exportedAt: Date(),
            serviceAliases: aliases,
            groups: groups.map { .init(name: $0.name, iconName: $0.iconName, sortOrder: $0.sortOrder) },
            rules: rules.map { r in
                .init(
                    ruleKindRaw: r.ruleKindRaw,
                    network: r.network,
                    prefixLength: r.prefixLength,
                    gatewayTypeRaw: r.gatewayType.rawValue,
                    gateway: r.gateway,
                    autoActivate: r.autoActivate,
                    proxyService: r.proxyService,
                    proxyPort: r.proxyPort,
                    proxyProtocolsRaw: r.proxyProtocolsRaw,
                    proxyTargets: r.proxyTargets,
                    groupNames: r.groups.map(\.name)
                )
            }
        )

        let panel = NSSavePanel()
        panel.title = "导出路由与分组配置"
        panel.allowedContentTypes = [.json]
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmm"
        panel.nameFieldStringValue = "StaticRouteHelper-Config-\(fmt.string(from: Date())).json"

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            let data = try enc.encode(payload)
            try data.write(to: url, options: .atomic)
            return "已导出 \(rules.count) 条规则、\(groups.count) 个分组与 \(aliases.count) 个网卡备注至 \(url.lastPathComponent)"
        } catch {
            return "导出失败：\(error.localizedDescription)"
        }
    }

    @MainActor
    static func importViaOpenPanel(context: ModelContext) -> String? {
        let panel = NSOpenPanel()
        panel.title = "导入路由与分组配置 (JSON)"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        do {
            let data = try Data(contentsOf: url)
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            let backup = try dec.decode(RouteConfigBackup.self, from: data)
            return applyBackup(backup, into: context)
        } catch {
            return "导入失败，请确认文件为有效的静态路由助手 JSON 备份：\(error.localizedDescription)"
        }
    }

    @MainActor
    private static func applyBackup(_ backup: RouteConfigBackup, into context: ModelContext) -> String {
        let existingGroups = (try? context.fetch(FetchDescriptor<RouteGroup>())) ?? []
        let existingRules = (try? context.fetch(FetchDescriptor<RouteRule>())) ?? []

        var groupByName: [String: RouteGroup] = Dictionary(uniqueKeysWithValues: existingGroups.map { ($0.name, $0) })
        var addedGroups = 0
        for g in backup.groups where groupByName[g.name] == nil {
            let created = RouteGroup(name: g.name, iconName: g.iconName, sortOrder: g.sortOrder)
            context.insert(created)
            groupByName[g.name] = created
            addedGroups += 1
        }

        var existingSignatures = Set(existingRules.map(ruleSignature))
        var addedRules = 0
        var skippedRules = 0
        var blockedGlobalProxies = 0

        for dto in backup.rules {
            // 拦截已下线的全局代理规则（空目标或包含 0.0.0.0/0）
            if dto.ruleKindRaw == "proxy" {
                let targets = dto.proxyTargets
                    .components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if targets.isEmpty || targets.contains("0.0.0.0/0") {
                    blockedGlobalProxies += 1
                    continue
                }
            }
            let sig = "\(dto.ruleKindRaw)|\(dto.network)/\(dto.prefixLength)|\(dto.gateway):\(dto.proxyPort)|\(dto.proxyService)|\(dto.proxyTargets)"
            if existingSignatures.contains(sig) {
                skippedRules += 1
                continue
            }
            let linkedGroups = dto.groupNames.compactMap { groupByName[$0] }
            let gwType = GatewayType(rawValue: dto.gatewayTypeRaw) ?? .ipAddress
            let rule = RouteRule(
                network: dto.network,
                prefixLength: dto.prefixLength,
                gatewayType: gwType,
                gateway: dto.gateway,
                isActive: false,
                autoActivate: dto.autoActivate,
                ruleKindRaw: dto.ruleKindRaw,
                proxyService: dto.proxyService,
                proxyPort: dto.proxyPort,
                proxyProtocolsRaw: dto.proxyProtocolsRaw,
                proxyTargets: dto.proxyTargets,
                groups: linkedGroups
            )
            context.insert(rule)
            for grp in linkedGroups { grp.routes.append(rule) }
            existingSignatures.insert(sig)
            addedRules += 1
        }

        for (svc, alias) in backup.serviceAliases where !alias.isEmpty {
            NetworkServiceManager.shared.setAlias(alias, for: svc)
        }

        context.saveOrLog(operation: "RouteConfigTransfer.import")
        let blockedNote = blockedGlobalProxies > 0 ? "，已拦截 \(blockedGlobalProxies) 条全局代理规则" : ""
        return "导入完成：新增 \(addedRules) 条规则、\(addedGroups) 个分组，跳过 \(skippedRules) 条重复规则\(blockedNote)，恢复 \(backup.serviceAliases.count) 个网卡备注。"
    }

    private static func ruleSignature(_ r: RouteRule) -> String {
        "\(r.ruleKindRaw)|\(r.network)/\(r.prefixLength)|\(r.gateway):\(r.proxyPort)|\(r.proxyService)|\(r.proxyTargets)"
    }
}
