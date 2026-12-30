//
//  RouteStateCalibrator.swift
//  StaticRouteHelper
//
//  应用启动时校准 SwiftData 中的 isActive 状态与实际系统路由表的一致性

import Foundation
import SwiftData

@available(macOS 14, *)
enum RouteStateCalibrator {

    /// 对比系统路由表与 SwiftData 中的 RouteRule，更新 isActive 字段使其与实际状态一致。
    /// 应在 RouterService.refreshSystemRoutes() 完成后调用。
    ///
    /// 接口型路由的特殊语义（issue #20 拔线场景）：内核在接口 link down 时
    /// 会保留 -interface 路由条目，仅凭"表里有条目"会误判为仍激活；
    /// 还需接口当前拥有 IPv4 地址（拔线即失）才算实际可用。
    /// 对比系统路由表与物理接口状态，校准所有规则（含静态路由与系统代理）的 isActive 状态。
    /// - Returns: 若存在原本激活的系统代理规则因拔线或重启失活，返回失活的服务名集合以便清理残留黑洞路由。
    @discardableResult
    @MainActor
    static func calibrate(rules: [RouteRule], systemRoutes: [SystemRouteEntry]) -> Set<String> {
        let interfacesWithIPv4 = SystemRouteReader.interfaceNamesWithIPv4()
        let serviceMap = SystemProxyExecutor.cachedHardwarePortDeviceMap()
        var deactivatedProxyServices: Set<String> = []

        for rule in rules {
            if rule.isProxyRule {
                guard rule.isActive else { continue }
                let isProxyStillValid = verifyActiveProxyRule(
                    rule,
                    systemRoutes: systemRoutes,
                    interfacesWithIPv4: interfacesWithIPv4,
                    serviceMap: serviceMap
                )
                if !isProxyStillValid {
                    rule.isActive = false
                    if !rule.proxyService.isEmpty {
                        deactivatedProxyServices.insert(rule.proxyService)
                    }
                }
                continue
            }

            let routeExists = systemRoutes.contains { entry in
                normalizeIPv4Destination(entry.destination) == rule.network && entry.gateway == rule.gateway
            }
            let isActuallyActive: Bool
            if rule.gatewayType == .interface {
                isActuallyActive = routeExists && interfacesWithIPv4.contains(rule.gateway)
            } else if !rule.proxyService.isEmpty, let boundIf = serviceMap[rule.proxyService], !boundIf.isEmpty {
                // 若静态路由显式绑定了某张网卡业务，该网卡拔线失去 IPv4 时同步判定离线
                isActuallyActive = routeExists && interfacesWithIPv4.contains(boundIf)
            } else {
                isActuallyActive = routeExists
            }
            if rule.isActive != isActuallyActive {
                rule.isActive = isActuallyActive
            }
        }
        return deactivatedProxyServices
    }

    /// 核验已标记激活的代理规则在物理链路与内核透明路由层是否仍然在线
    @MainActor
    private static func verifyActiveProxyRule(
        _ rule: RouteRule,
        systemRoutes: [SystemRouteEntry],
        interfacesWithIPv4: Set<String>,
        serviceMap: [String: String]
    ) -> Bool {
        // 1. 若绑定服务对应明确硬件网卡（如 iPhone USB -> en8），拔线失去 IPv4 时立即判为失活
        if let bsdIf = serviceMap[rule.proxyService], !bsdIf.isEmpty {
            if !interfacesWithIPv4.contains(bsdIf) {
                return false
            }
        }

        // 2. 若含 IP/CIDR 分流目标，内核路由表中必须存在指向受管 utun 对端网关的对应条目
        let ipTargets = rule.proxyIPRouteTargets
        if !ipTargets.isEmpty {
            for target in ipTargets {
                let expectedDests: [String] = (target.network == "0.0.0.0" && target.mask == "0.0.0.0")
                    ? ["0.0.0.0", "128.0.0.0"]
                    : [normalizeIPv4Destination(target.network)]
                let allPresent = expectedDests.allSatisfy { dest in
                    systemRoutes.contains { entry in
                        normalizeIPv4Destination(entry.destination) == dest
                            && ProxyTunnelCoordinator.isManagedTunPeerGateway(entry.gateway)
                    }
                }
                if !allPresent { return false }
            }
        }
        return true
    }
}
