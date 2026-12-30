//
//  RouteConflictDetector.swift
//  StaticRouteHelper
//
//  CIDR 网段重叠与静态路由/代理分流冲突检测器，输出明确的最长前缀匹配（LPM）优先级提醒。
//

import Foundation

struct RouteConflictWarning: Identifiable, Equatable {
    let id: String
    let peerTitle: String
    let message: String
}

@available(macOS 14, *)
enum RouteConflictDetector {

    /// 提取规则对应的全部 IPv4 网段集合（静态路由为自身网段，代理规则为其 IP/CIDR 分流目标）
    static func cidrs(of rule: RouteRule) -> [(network: String, prefix: Int)] {
        if !rule.isProxyRule {
            guard let norm = IPv4CIDRUtils.normalizeNetwork(ip: rule.network, prefixLength: rule.prefixLength) else {
                return []
            }
            return [(norm.network, rule.prefixLength)]
        }
        return rule.proxyTargetList.compactMap { raw in
            guard let parsed = IPv4CIDRUtils.parseCIDR(raw) else { return nil }
            return (parsed.network, parsed.prefixLength)
        }
    }

    /// 检测某组待保存网段与现有规则列表之间的冲突/重叠关系
    static func detect(
        candidateCIDRs: [(network: String, prefix: Int)],
        candidateIsProxy: Bool,
        excludingRuleID: UUID?,
        against rules: [RouteRule],
        activeOnly: Bool = false
    ) -> [RouteConflictWarning] {
        guard !candidateCIDRs.isEmpty else { return [] }
        var warnings: [RouteConflictWarning] = []

        for peer in rules {
            if let excl = excludingRuleID, peer.id == excl { continue }
            if activeOnly && !peer.isActive { continue }
            let peerCIDRs = cidrs(of: peer)
            guard !peerCIDRs.isEmpty else { continue }

            for c in candidateCIDRs {
                let cMask = IPv4CIDRUtils.maskString(for: c.prefix)
                for p in peerCIDRs {
                    let pMask = IPv4CIDRUtils.maskString(for: p.prefix)
                    if IPv4CIDRUtils.subnetsOverlap(ipA: c.network, maskA: cMask, ipB: p.network, maskB: pMask) {
                        let peerDesc = peer.isProxyRule
                            ? "代理规则 \(p.network)/\(p.prefix) (\(peer.gateway):\(peer.proxyPort))"
                            : "静态路由 \(p.network)/\(p.prefix) → \(peer.gateway)"
                        let msg: String
                        if c.network == p.network && c.prefix == p.prefix {
                            msg = "与「\(peerDesc)」目标网段完全重复，同时激活会产生路由覆盖冲突"
                        } else if c.prefix > p.prefix {
                            msg = "被「\(peerDesc)」覆盖，按最长前缀原则本规则 (/\(c.prefix)) 将优先命中"
                        } else if c.prefix < p.prefix {
                            msg = "包含「\(peerDesc)」，更精确的 /\(p.prefix) 规则将优先命中"
                        } else {
                            msg = "与「\(peerDesc)」存在网段重叠"
                        }
                        let kindHint = (candidateIsProxy != peer.isProxyRule) ? "（静态路由与代理隧道重叠）" : ""
                        let key = "\(peer.id.uuidString)-\(c.network)/\(c.prefix)-\(p.network)/\(p.prefix)"
                        if !warnings.contains(where: { $0.id == key }) {
                            warnings.append(RouteConflictWarning(id: key, peerTitle: peerDesc, message: msg + kindHint))
                        }
                        break
                    }
                }
            }
        }
        return warnings
    }

    /// 检查某条已激活规则是否与其他已激活规则存在网段重叠
    static func activeConflictSummary(for rule: RouteRule, in allRules: [RouteRule]) -> String? {
        guard rule.isActive else { return nil }
        let items = detect(
            candidateCIDRs: cidrs(of: rule),
            candidateIsProxy: rule.isProxyRule,
            excludingRuleID: rule.id,
            against: allRules,
            activeOnly: true
        )
        guard !items.isEmpty else { return nil }
        return items.map(\.message).joined(separator: "\n")
    }
}
