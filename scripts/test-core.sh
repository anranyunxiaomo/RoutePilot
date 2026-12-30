#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/srh_core_tests.XXXXXX")"
trap 'rm -rf "${TMP_DIR}"' EXIT

cat > "${TMP_DIR}/TestStubs.swift" <<'EOF'
import Foundation

// 轻量桩类型：隔离 SwiftData @Model 宏与系统外部依赖，确保核心纯逻辑单测秒级离线运行
enum SystemProxyExecutor {
    static func hardwarePortDeviceMap() -> [String: String] { [:] }
}
struct SystemRouteEntry {
    let destination: String
    let gateway: String
    let networkInterface: String
}
enum SystemRouteReader {
    static func readRoutes() -> [SystemRouteEntry] { [] }
    static func interfaceNamesWithIPv4() -> Set<String> { [] }
}
func normalizeIPv4Destination(_ destination: String) -> String {
    let parts = destination.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count < 4 else { return destination }
    return destination + String(repeating: ".0", count: 4 - parts.count)
}

@available(macOS 14, *)
final class RouteRule {
    var id: UUID
    var network: String
    var prefixLength: Int
    var gatewayType: GatewayType
    var gateway: String
    var isActive: Bool
    var isProxyRule: Bool
    var proxyPort: Int
    var proxyService: String
    var proxyUsesSOCKS: Bool
    var fallbackTunProxyURL: String
    var proxyTargetList: [String]
    var proxyIPRouteTargets: [TunRouteTarget]

    var isSplitProxy: Bool { isProxyRule && !proxyTargetList.isEmpty && !proxyTargetList.contains("0.0.0.0/0") }
    var isLegacyGlobalProxy: Bool { isProxyRule && !isSplitProxy }
    var proxyDomainTargets: [String] { proxyTargetList.filter { IPv4CIDRUtils.parseCIDR($0) == nil } }
    var hasIPProxyTargets: Bool { isProxyRule && !proxyIPRouteTargets.isEmpty }
    var hasDomainProxyTargets: Bool { isProxyRule && !proxyDomainTargets.isEmpty }
    var isPureCIDRProxy: Bool { isSplitProxy && hasIPProxyTargets && !hasDomainProxyTargets }
    var exactCIDRKeys: Set<String> {
        if !isProxyRule {
            guard let norm = IPv4CIDRUtils.normalizeNetwork(ip: network, prefixLength: prefixLength) else {
                return ["\(network)/\(prefixLength)"]
            }
            return ["\(norm.network)/\(prefixLength)"]
        }
        return Set(proxyTargetList.compactMap { raw in
            guard let parsed = IPv4CIDRUtils.parseCIDR(raw), parsed.prefixLength > 0 else { return nil }
            return "\(parsed.network)/\(parsed.prefixLength)"
        })
    }

    init(
        id: UUID = UUID(),
        network: String,
        prefixLength: Int,
        gatewayType: GatewayType = .ipAddress,
        gateway: String,
        isActive: Bool = true,
        isProxyRule: Bool = false,
        proxyPort: Int = 1082,
        proxyService: String = "",
        proxyUsesSOCKS: Bool = true,
        fallbackTunProxyURL: String = "",
        proxyTargetList: [String] = [],
        proxyIPRouteTargets: [TunRouteTarget] = []
    ) {
        self.id = id
        self.network = network
        self.prefixLength = prefixLength
        self.gatewayType = gatewayType
        self.gateway = gateway
        self.isActive = isActive
        self.isProxyRule = isProxyRule
        self.proxyPort = proxyPort
        self.proxyService = proxyService
        self.proxyUsesSOCKS = proxyUsesSOCKS
        self.fallbackTunProxyURL = fallbackTunProxyURL
        self.proxyTargetList = proxyTargetList
        self.proxyIPRouteTargets = proxyIPRouteTargets
    }
}
EOF

cat > "${TMP_DIR}/main.swift" <<'EOF'
import Foundation

var passed = 0
var failed = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    if condition() {
        passed += 1
    } else {
        failed += 1
        fputs("❌ FAIL [\(file):\(line)] \(message)\n", stderr)
    }
}

// 1. IPv4CIDRUtils 测试
expect(IPv4CIDRUtils.parseIPv4("192.168.1.1") == 0xC0A80101, "parseIPv4 valid")
expect(IPv4CIDRUtils.parseIPv4("256.0.0.1") == nil, "parseIPv4 out of range")
expect(IPv4CIDRUtils.maskString(for: 24) == "255.255.255.0", "mask /24")
expect(IPv4CIDRUtils.maskString(for: 0) == "0.0.0.0", "mask /0")
expect(IPv4CIDRUtils.maskString(for: 32) == "255.255.255.255", "mask /32")
if let norm = IPv4CIDRUtils.normalizeNetwork(ip: "10.20.30.40", prefixLength: 16) {
    expect(norm.network == "10.20.0.0" && norm.mask == "255.255.0.0", "normalizeNetwork /16")
} else {
    expect(false, "normalizeNetwork should succeed")
}
expect(IPv4CIDRUtils.subnetsOverlap(ipA: "10.0.0.0", maskA: "255.0.0.0", ipB: "10.20.0.0", maskB: "255.255.0.0"), "overlap parent/child")
expect(!IPv4CIDRUtils.subnetsOverlap(ipA: "10.0.0.0", maskA: "255.255.0.0", ipB: "10.1.0.0", maskB: "255.255.0.0"), "non-overlap siblings")

// 2. ProxyTunnelCoordinator 精确托管网段与 utun88~95 集合测试
if #available(macOS 14, *) {
    expect(ProxyTunnelCoordinator.isManagedTunPeerGateway("198.19.240.2"), "240.2 managed")
    expect(ProxyTunnelCoordinator.isManagedTunPeerGateway("198.19.247.2"), "247.2 managed")
    expect(!ProxyTunnelCoordinator.isManagedTunPeerGateway("198.19.248.2"), "248.2 not managed")
    expect(!ProxyTunnelCoordinator.isManagedTunPeerGateway("198.19.256.2"), "256.2 invalid")
    expect(!ProxyTunnelCoordinator.isManagedTunPeerGateway("198.18.0.2"), "198.18.0.2 Clash fake-ip not managed")
    expect(ProxyTunnelCoordinator.managedDeviceNames.contains("utun88"), "utun88 managed")
    expect(ProxyTunnelCoordinator.managedDeviceNames.contains("utun95"), "utun95 managed")
    expect(!ProxyTunnelCoordinator.managedDeviceNames.contains("utun9"), "utun9 not managed")
    expect(!ProxyTunnelCoordinator.managedDeviceNames.contains("utun96"), "utun96 not managed")
}

// 3. 同网段互斥判定 & 纯 CIDR 代理 vs 混合/历史全局代理边界测试
if #available(macOS 14, *) {
    let staticRule = RouteRule(network: "20.70.0.0", prefixLength: 16, gateway: "20.70.8.1", isActive: true)
    let pureCIDRProxy = RouteRule(
        network: "0.0.0.0", prefixLength: 0, gateway: "172.20.10.1", isActive: true, isProxyRule: true,
        proxyTargetList: ["20.70.0.0/16"],
        proxyIPRouteTargets: [TunRouteTarget(network: "20.70.0.0", mask: "255.255.0.0")]
    )
    let mixedProxy = RouteRule(
        network: "0.0.0.0", prefixLength: 0, gateway: "172.20.10.1", isActive: true, isProxyRule: true,
        proxyTargetList: ["20.70.0.0/16", "corp.internal"],
        proxyIPRouteTargets: [TunRouteTarget(network: "20.70.0.0", mask: "255.255.0.0")]
    )
    let legacyGlobal = RouteRule(
        network: "0.0.0.0", prefixLength: 0, gateway: "172.20.10.1", isActive: false, isProxyRule: true,
        proxyTargetList: []
    )
    let defaultZeroProxy = RouteRule(
        network: "0.0.0.0", prefixLength: 0, gateway: "172.20.10.1", isActive: false, isProxyRule: true,
        proxyTargetList: ["0.0.0.0/0"]
    )
    expect(!staticRule.exactCIDRKeys.isDisjoint(with: pureCIDRProxy.exactCIDRKeys), "same CIDR triggers mutual exclusion")
    expect(pureCIDRProxy.isPureCIDRProxy, "pure CIDR proxy eligible for auto-bypass")
    expect(!mixedProxy.isPureCIDRProxy && mixedProxy.hasDomainProxyTargets, "mixed proxy excluded from auto-bypass to prevent oscillation")
    expect(legacyGlobal.isLegacyGlobalProxy && !legacyGlobal.isSplitProxy, "empty target blocked as legacy global proxy")
    expect(defaultZeroProxy.isLegacyGlobalProxy && !defaultZeroProxy.isSplitProxy, "0.0.0.0/0 blocked as legacy global proxy")
}

// 4. RouteConflictDetector 测试
if #available(macOS 14, *) {
    let r1 = RouteRule(network: "10.0.0.0", prefixLength: 8, gatewayType: .ipAddress, gateway: "192.168.1.1", isActive: true)
    let r2 = RouteRule(network: "10.20.0.0", prefixLength: 16, gatewayType: .ipAddress, gateway: "192.168.2.1", isActive: true)
    let r3 = RouteRule(network: "172.16.0.0", prefixLength: 12, gatewayType: .ipAddress, gateway: "192.168.3.1", isActive: true)
    let warnings = RouteConflictDetector.detect(
        candidateCIDRs: [("10.20.0.0", 16)],
        candidateIsProxy: false,
        excludingRuleID: r2.id,
        against: [r1, r2, r3],
        activeOnly: true
    )
    expect(warnings.count == 1 && warnings[0].message.contains("优先命中"), "LPM conflict detected against /8")
    let noConflict = RouteConflictDetector.detect(
        candidateCIDRs: [("192.168.100.0", 24)],
        candidateIsProxy: false,
        excludingRuleID: nil,
        against: [r1, r2, r3],
        activeOnly: true
    )
    expect(noConflict.isEmpty, "disjoint subnet has no conflict")
}

// 5. InterfaceThroughputSampler 格式化测试
if #available(macOS 14, *) {
    expect(InterfaceThroughputSampler.formatRate(0) == "0 B/s", "formatRate 0")
    expect(InterfaceThroughputSampler.formatRate(512) == "512 B/s", "formatRate bytes")
    expect(InterfaceThroughputSampler.formatRate(1536).contains("KB/s"), "formatRate KB/s")
    expect(InterfaceThroughputSampler.formatRate(2 * 1024 * 1024).contains("MB/s"), "formatRate MB/s")
    expect(InterfaceThroughputSampler.formatBytes(1024).contains("KB"), "formatBytes KB")
}

// 6. InternalSocketInspector IPv4-mapped IPv6 提取测试
do {
    let mapped: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 20, 70, 16, 204]
    let ip = InternalSocketInspector.extractIPv4FromIPv6Bytes(mapped)
    expect(ip.map(IPv4CIDRUtils.formatIPv4) == "20.70.16.204", "extract IPv4-mapped IPv6")
    let pureV6: [UInt8] = [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    expect(InternalSocketInspector.extractIPv4FromIPv6Bytes(pureV6) == nil, "ignore pure IPv6")
}

if failed > 0 {
    fputs("❌ Core logic tests failed: \(failed) failed, \(passed) passed\n", stderr)
    exit(1)
}
print("✅ Swift core logic tests passed (\(passed) assertions)")
EOF

xcrun swiftc -O \
  -sdk "${SDK}" \
  -target arm64-apple-macos14.0 \
  -module-cache-path "${TMP_DIR}/modcache" \
  "${PROJECT_ROOT}/Shared/RouterCommand.swift" \
  "${PROJECT_ROOT}/RoutePilot/Model/RouteValidator.swift" \
  "${PROJECT_ROOT}/RoutePilot/Model/RouteConflictDetector.swift" \
  "${PROJECT_ROOT}/RoutePilot/Services/ProxyTunnelCoordinator.swift" \
  "${PROJECT_ROOT}/RoutePilot/Services/InterfaceThroughputSampler.swift" \
  "${PROJECT_ROOT}/RoutePilot/Services/InternalSocketInspector.swift" \
  "${TMP_DIR}/TestStubs.swift" \
  "${TMP_DIR}/main.swift" \
  -o "${TMP_DIR}/core_tests"

"${TMP_DIR}/core_tests"
