//
//  InternalSocketInspector.swift
//  StaticRouteHelper
//
//  基于 macOS 原生 libproc API 的按需内网活跃连接透视器（纯 Swift、零子进程、零 root）。
//  仅枚举远端 IPv4 命中指定 CIDR 网段的活跃连接，并通过本地源 IP 反查实际出口网卡。
//

import Darwin
import Foundation

enum OutboundMatchKind: Equatable, Sendable {
    case expectedDirect(String)
    case expectedTun(String)
    case drifted(String)
    case unknown
}

struct InternalConnectionItem: Identifiable, Equatable, Sendable {
    let id: String
    let pid: Int32
    let processName: String
    let proto: String
    let localIP: String
    let localPort: UInt16
    let remoteIP: String
    let remotePort: UInt16
    let stateLabel: String
    let outboundMatch: OutboundMatchKind
}

enum InternalSocketInspector {
    /// 按需扫描当前用户进程中远端 IP 落入指定 CIDR 的活跃 IPv4 TCP/UDP 连接
    static func scanConnections(
        matchingCIDRs cidrs: [String],
        expectedDirectInterface: String?,
        expectedTunLocalIPs: Set<String>,
        interfaceIPMap: [String: String]
    ) async -> [InternalConnectionItem] {
        let parsedCIDRs = cidrs.compactMap(IPv4CIDRUtils.parseCIDR)
        guard !parsedCIDRs.isEmpty else { return [] }

        return await Task.detached(priority: .userInitiated) {
            Self.scanSync(
                parsedCIDRs: parsedCIDRs,
                expectedDirectInterface: expectedDirectInterface,
                expectedTunLocalIPs: expectedTunLocalIPs,
                interfaceIPMap: interfaceIPMap
            )
        }.value
    }

    private static func scanSync(
        parsedCIDRs: [(network: String, prefixLength: Int)],
        expectedDirectInterface: String?,
        expectedTunLocalIPs: Set<String>,
        interfaceIPMap: [String: String]
    ) -> [InternalConnectionItem] {
        // proc_listallpids 返回的是 PID 个数（非字节数），而传入 buffer 大小单位为字节
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }
        let capacity = Int(estimatedCount) + 128
        var pids = [pid_t](repeating: 0, count: capacity)
        let actualCount = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard actualCount > 0 else { return [] }
        let pidCount = min(pids.count, Int(actualCount))

        var ipToInterface: [String: String] = [:]
        for (iface, ip) in interfaceIPMap where !ip.isEmpty { ipToInterface[ip] = iface }

        let fdStride = MemoryLayout<proc_fdinfo>.stride
        let sockInfoSize = Int32(MemoryLayout<socket_fdinfo>.size)
        var results: [InternalConnectionItem] = []; var seenIDs = Set<String>()

        for idx in 0..<pidCount {
            let pid = pids[idx]
            guard pid > 0 else { continue }
            let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBytes > 0 else { continue }
            let fdCount = Int(fdBytes) / fdStride
            var fdList = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCount)
            let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fdList, Int32(fdCount * fdStride))
            guard filled > 0 else { continue }

            var cachedProcessName: String?
            for fIdx in 0..<min(fdCount, Int(filled) / fdStride) {
                let fdInfo = fdList[fIdx]
                guard fdInfo.proc_fdtype == PROX_FDTYPE_SOCKET else { continue }
                var sockInfo = socket_fdinfo()
                guard proc_pidfdinfo(pid, fdInfo.proc_fd, PROC_PIDFDSOCKETINFO, &sockInfo, sockInfoSize) == sockInfoSize else { continue }
                let sockFamily = sockInfo.psi.soi_family
                guard sockFamily == AF_INET || sockFamily == AF_INET6 else { continue }

                let kind = sockInfo.psi.soi_kind
                guard kind == SOCKINFO_TCP || kind == SOCKINFO_IN else { continue }

                let ini: in_sockinfo; let proto: String; let stateLabel: String
                if kind == SOCKINFO_TCP {
                    let tcp = sockInfo.psi.soi_proto.pri_tcp
                    if tcp.tcpsi_state == TSI_S_LISTEN || tcp.tcpsi_state == TSI_S_CLOSED { continue }
                    ini = tcp.tcpsi_ini; proto = "TCP"; stateLabel = tcpStateName(tcp.tcpsi_state)
                } else {
                    ini = sockInfo.psi.soi_proto.pri_in; proto = "UDP"; stateLabel = "ACTIVE"
                }

                guard let remoteHostOrder = extractIPv4HostOrder(from: ini.insi_faddr, family: sockFamily, vflag: ini.insi_vflag),
                      remoteHostOrder != 0 else { continue }
                guard parsedCIDRs.contains(where: {
                    IPv4CIDRUtils.contains(ip: remoteHostOrder, network: $0.network, prefixLength: $0.prefixLength)
                }) else { continue }

                let localHostOrder = extractIPv4HostOrder(from: ini.insi_laddr, family: sockFamily, vflag: ini.insi_vflag) ?? 0
                let localIP = IPv4CIDRUtils.formatIPv4(localHostOrder)
                let remoteIP = IPv4CIDRUtils.formatIPv4(remoteHostOrder)
                let localPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
                let remotePort = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport))
                let procName = cachedProcessName ?? { let n = readProcessName(pid: pid); cachedProcessName = n; return n }()

                let id = "\(pid)-\(proto)-\(localIP):\(localPort)-\(remoteIP):\(remotePort)"
                guard seenIDs.insert(id).inserted else { continue }

                let outbound = classifyOutbound(
                    localIP: localIP, expectedDirectInterface: expectedDirectInterface,
                    expectedTunLocalIPs: expectedTunLocalIPs, interfaceIPMap: interfaceIPMap, ipToInterface: ipToInterface
                )
                results.append(InternalConnectionItem(
                    id: id, pid: pid, processName: procName, proto: proto,
                    localIP: localIP, localPort: localPort, remoteIP: remoteIP, remotePort: remotePort,
                    stateLabel: stateLabel, outboundMatch: outbound
                ))
            }
        }

        return results.sorted { lhs, rhs in
            let nameCmp = lhs.processName.localizedCaseInsensitiveCompare(rhs.processName)
            if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
            if lhs.remoteIP != rhs.remoteIP { return lhs.remoteIP < rhs.remoteIP }
            return lhs.remotePort < rhs.remotePort
        }
    }

    /// 兼容纯 IPv4 与 macOS 双栈 AF_INET6（IPv4-mapped `::ffff:a.b.c.d`）地址提取
    private static func extractIPv4HostOrder(from addr: in_sockinfo.__Unnamed_union_insi_faddr, family: Int32, vflag: UInt8) -> UInt32? {
        if family == AF_INET || (vflag & UInt8(INI_IPV4)) != 0 {
            let raw = addr.ina_46.i46a_addr4.s_addr
            if raw != 0 { return UInt32(bigEndian: raw) }
        }
        var v6 = addr.ina_6
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        return extractIPv4FromIPv6Bytes(bytes)
    }

    private static func extractIPv4HostOrder(from addr: in_sockinfo.__Unnamed_union_insi_laddr, family: Int32, vflag: UInt8) -> UInt32? {
        if family == AF_INET || (vflag & UInt8(INI_IPV4)) != 0 {
            let raw = addr.ina_46.i46a_addr4.s_addr
            if raw != 0 { return UInt32(bigEndian: raw) }
        }
        var v6 = addr.ina_6
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        return extractIPv4FromIPv6Bytes(bytes)
    }

    /// 若 16 字节 IPv6 地址为 IPv4-mapped（`::ffff:a.b.c.d`），返回主机序 IPv4 数值；否则返回 nil
    static func extractIPv4FromIPv6Bytes(_ bytes: [UInt8]) -> UInt32? {
        guard bytes.count == 16 else { return nil }
        for i in 0..<10 where bytes[i] != 0 { return nil }
        guard bytes[10] == 0xFF, bytes[11] == 0xFF else { return nil }
        return (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
    }

    private static func classifyOutbound(
        localIP: String,
        expectedDirectInterface: String?,
        expectedTunLocalIPs: Set<String>,
        interfaceIPMap: [String: String],
        ipToInterface: [String: String]
    ) -> OutboundMatchKind {
        guard !localIP.isEmpty, localIP != "0.0.0.0" else { return .unknown }
        if expectedTunLocalIPs.contains(localIP) {
            return .expectedTun(ipToInterface[localIP] ?? "utun88")
        }
        if let expectedIf = expectedDirectInterface, !expectedIf.isEmpty, interfaceIPMap[expectedIf] == localIP {
            return .expectedDirect(expectedIf)
        }
        if let actualIf = ipToInterface[localIP] {
            return .drifted(actualIf)
        }
        return .unknown
    }

    private static func readProcessName(pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 256)
        let len = proc_name(pid, &buf, UInt32(buf.count))
        if len > 0 { return String(cString: buf) }
        return "PID \(pid)"
    }

    private static func formatIPv4(_ addr: in_addr) -> String {
        var mutable = addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        return inet_ntop(AF_INET, &mutable, &buf, socklen_t(INET_ADDRSTRLEN)) != nil ? String(cString: buf) : ""
    }

    private static func tcpStateName(_ state: Int32) -> String {
        switch state {
        case TSI_S_ESTABLISHED: return "ESTABLISHED"
        case TSI_S_SYN_SENT: return "SYN_SENT"
        case TSI_S_SYN_RECEIVED: return "SYN_RECV"
        case TSI_S_FIN_WAIT_1, TSI_S_FIN_WAIT_2: return "FIN_WAIT"
        case TSI_S__CLOSE_WAIT: return "CLOSE_WAIT"
        case TSI_S_TIME_WAIT: return "TIME_WAIT"
        case TSI_S_LAST_ACK: return "LAST_ACK"
        default: return "TCP"
        }
    }
}
