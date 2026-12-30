//
//  RouteGroup.swift
//  StaticRouteHelper
//

import Foundation
import SwiftData

/// 表示一个路由分组（如 "Office VPN"、"Home VPN"）
/// 与 RouteRule 构成多对多关系：一条路由可属于多个分组，一个分组可包含多条路由
@available(macOS 14, *)
@Model
final class RouteGroup {
    var id: UUID
    /// 分组名称
    var name: String
    /// 可选的 SF Symbol 图标名称（如 "network"、"lock.shield"）
    var iconName: String?
    /// 排序顺序（越小越靠前）
    var sortOrder: Int
    var createdAt: Date
    /// 该分组关联的路由规则（多对多关系的正向端）
    @Relationship(inverse: \RouteRule.groups)
    var routes: [RouteRule]
    /// 场景自动触发：绑定的网络服务名（如 "USB 10/100/1000 LAN"），为空表示未启用自动触发
    var autoTriggerService: String = ""
    /// 场景自动触发：可选 IPv4 地址或网关前缀过滤（如 "20.70."），为空表示仅按网卡在线判定
    var autoTriggerSubnetPrefix: String = ""
    /// 触发激活时是否独占（停用其他非本分组规则）
    var autoExclusiveActivate: Bool = false
    /// 绑定网卡离线或网段不匹配时是否自动停用本分组规则
    var autoDeactivateOnDisconnect: Bool = true

    /// 是否已配置网络环境自动触发
    var hasAutoTrigger: Bool {
        !autoTriggerService.trimmingCharacters(in: .whitespaces).isEmpty
    }

    init(
        id: UUID = UUID(),
        name: String,
        iconName: String? = nil,
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        routes: [RouteRule] = [],
        autoTriggerService: String = "",
        autoTriggerSubnetPrefix: String = "",
        autoExclusiveActivate: Bool = false,
        autoDeactivateOnDisconnect: Bool = true
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.routes = routes
        self.autoTriggerService = autoTriggerService
        self.autoTriggerSubnetPrefix = autoTriggerSubnetPrefix
        self.autoExclusiveActivate = autoExclusiveActivate
        self.autoDeactivateOnDisconnect = autoDeactivateOnDisconnect
    }
}
