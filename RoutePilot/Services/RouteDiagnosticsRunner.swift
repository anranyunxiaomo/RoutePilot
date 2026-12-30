//
//  RouteDiagnosticsRunner.swift
//  StaticRouteHelper
//
//  端到端链路连通性诊断与内核路由仿真引擎：DNS 解析、规则命中比对、route -n get 内核出口查询与非阻塞 TCP/代理实测。
//

import Darwin
import Foundation

struct DiagStepResult: Identifiable, Equatable {
    enum Status: Equatable { case ok, warning, failed, info }
    let id: String; let index: Int; let title: String; let status: Status
    let summary: String; let detail: String; let latencyMs: Int?
}

struct ConnectivityDiagReport: Equatable {
    let rawInput: String; let host: String; let port: UInt16
    let resolvedIP: String; let timestamp: Date; let steps: [DiagStepResult]
    var overallOK: Bool { !steps.contains { $0.status == .failed } }

    var plainTextSummary: String {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines = ["=== 静态路由助手 · 链路连通性诊断报告 ===", "时间: \(fmt.string(from: timestamp))", "目标: \(host):\(port) (IP: \(resolvedIP.isEmpty ? "未解析" : resolvedIP))", ""]
        for s in steps {
            let tag = s.status == .ok ? "[正常]" : (s.status == .failed ? "[失败]" : (s.status == .warning ? "[警告]" : "[信息]"))
            lines.append("\(s.index). \(s.title) \(tag)\(s.latencyMs.map { " (\($0) ms)" } ?? ""): \(s.summary)")
            if !s.detail.isEmpty { lines.append("   \(s.detail)") }
        }
        return lines.joined(separator: "\n")
    }
}

struct RuleDiagSnapshot: Sendable {
    let isProxy: Bool; let isActive: Bool; let cidr: String; let network: String
    let prefixLength: Int; let gateway: String; let proxyPort: Int; let proxyService: String; let proxyTargets: [String]
}

enum RouteDiagnosticsRunner {

    /// 解析用户输入（支持 "20.70.16.204:3306"、"https://a.com/x"、"20.70.16.204"）
    static func parseTarget(_ raw: String, fallbackPort: UInt16 = 443) -> (host: String, port: UInt16)? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var defaultPort = fallbackPort
        if text.lowercased().hasPrefix("http://") {
            defaultPort = 80
            text = String(text.dropFirst(7))
        } else if text.lowercased().hasPrefix("https://") {
            defaultPort = 443
            text = String(text.dropFirst(8))
        }
        if let slash = text.firstIndex(of: "/") {
            text = String(text[..<slash])
        }
        if let colon = text.lastIndex(of: ":"), let p = UInt16(text[text.index(after: colon)...]), p > 0 {
            let h = String(text[..<colon]).trimmingCharacters(in: .whitespaces)
            return h.isEmpty ? nil : (h, p)
        }
        return (text, defaultPort)
    }

    /// 执行完整四步链路诊断
    static func run(rawTarget: String, rules: [RuleDiagSnapshot], serviceDeviceMap: [String: String]) async -> ConnectivityDiagReport {
        guard let parsed = parseTarget(rawTarget) else {
            return ConnectivityDiagReport(
                rawInput: rawTarget, host: rawTarget, port: 0, resolvedIP: "", timestamp: Date(),
                steps: [DiagStepResult(id: "parse", index: 1, title: "目标格式校验", status: .failed, summary: "无法解析目标地址", detail: "请输入如 20.70.16.204:3306 或 example.com:443", latencyMs: nil)]
            )
        }

        return await Task.detached(priority: .userInitiated) {
            var steps: [DiagStepResult] = []

            // 1. 目标解析（IPv4 或 DNS + IPv6 AAAA 泄露提示）
            let (resolvedIP, dnsMs, dnsErr) = resolveIPv4(parsed.host)
            let isLiteralIPv4 = RouteValidator.isValidIPv4(parsed.host)
            if !resolvedIP.isEmpty {
                steps.append(DiagStepResult(
                    id: "dns", index: 1, title: "目标地址解析",
                    status: .ok,
                    summary: isLiteralIPv4 ? "IPv4 直连地址 \(resolvedIP)" : "解析成功 → \(resolvedIP)",
                    detail: isLiteralIPv4 ? "无需 DNS 查询" : "系统 DNS 解析耗时 \(dnsMs) ms",
                    latencyMs: isLiteralIPv4 ? 0 : dnsMs
                ))
            } else {
                steps.append(DiagStepResult(
                    id: "dns", index: 1, title: "目标地址解析",
                    status: .failed,
                    summary: "域名解析失败",
                    detail: dnsErr ?? "请检查 DNS 设置或网络连通性",
                    latencyMs: dnsMs
                ))
            }
            if !isLiteralIPv4, let ipv6 = resolveIPv6(parsed.host) {
                steps.append(DiagStepResult(
                    id: "ipv6", index: steps.count + 1, title: "IPv6 (AAAA) 兼容性检查", status: .warning,
                    summary: "检测到 IPv6 记录 (\(ipv6))",
                    detail: "当前仅托管 IPv4 定向通道，如访问异常请改用 IPv4 或关闭内网 DNS 的 AAAA 返回", latencyMs: nil
                ))
            }

            // 2. 应用规则命中仿真
            let matchInfo = matchRules(host: parsed.host, resolvedIP: resolvedIP, rules: rules)
            steps.append(DiagStepResult(
                id: "rule", index: steps.count + 1, title: "受管规则命中仿真", status: matchInfo.status,
                summary: matchInfo.summary, detail: matchInfo.detail, latencyMs: nil
            ))

            // 3. macOS 内核实际路由决策 (route -n get)
            let kernelRoute = queryKernelRoute(target: resolvedIP.isEmpty ? parsed.host : resolvedIP)
            steps.append(DiagStepResult(
                id: "kernel", index: steps.count + 1, title: "内核实际路由出口", status: kernelRoute.ok ? .ok : .warning,
                summary: kernelRoute.summary, detail: kernelRoute.detail, latencyMs: nil
            ))

            // 4. 端到端 TCP / 上游代理拨号实测
            let probeResult = probeEndpoint(targetIP: resolvedIP, port: parsed.port, matchedProxy: matchInfo.matchedProxy, serviceDeviceMap: serviceDeviceMap)
            steps.append(DiagStepResult(
                id: "probe", index: steps.count + 1, title: matchInfo.matchedProxy != nil ? "代理网关连通性实测" : "目标端口 TCP 握手实测",
                status: probeResult.ok ? .ok : .failed, summary: probeResult.summary, detail: probeResult.detail, latencyMs: probeResult.latencyMs
            ))

            return ConnectivityDiagReport(
                rawInput: rawTarget, host: parsed.host, port: parsed.port,
                resolvedIP: resolvedIP, timestamp: Date(), steps: steps
            )
        }.value
    }

    // MARK: - Helpers

    private static func resolveIPv4(_ host: String) -> (String, Int, String?) {
        if RouteValidator.isValidIPv4(host) { return (host, 0, nil) }
        let t0 = CFAbsoluteTimeGetCurrent()
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, nil, &hints, &res)
        let ms = max(1, Int((CFAbsoluteTimeGetCurrent() - t0) * 1000))
        guard rc == 0, let first = res else {
            let msg = String(cString: gai_strerror(rc))
            return ("", ms, msg)
        }
        defer { freeaddrinfo(res) }
        var addrBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        if let sa = first.pointee.ai_addr {
            var sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            inet_ntop(AF_INET, &sin, &addrBuf, socklen_t(INET_ADDRSTRLEN))
            return (String(cString: addrBuf), ms, nil)
        }
        return ("", ms, "未返回有效 IPv4 记录")
    }

    private static func resolveIPv6(_ host: String) -> String? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET6, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }
        guard let sa = first.pointee.ai_addr else { return nil }
        var sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return inet_ntop(AF_INET6, &sin6, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil ? String(cString: buf) : nil
    }

    private static func matchRules(host: String, resolvedIP: String, rules: [RuleDiagSnapshot]) -> (status: DiagStepResult.Status, summary: String, detail: String, matchedProxy: RuleDiagSnapshot?) {
        let active = rules.filter(\.isActive)
        let ipNum = IPv4CIDRUtils.parseIPv4(resolvedIP)

        // 优先匹配最精确的静态路由 (LPM)
        var bestStatic: RuleDiagSnapshot?
        for r in active where !r.isProxy {
            if let ipNum, IPv4CIDRUtils.contains(ip: ipNum, network: r.network, prefixLength: r.prefixLength) {
                if bestStatic == nil || r.prefixLength > (bestStatic?.prefixLength ?? -1) {
                    bestStatic = r
                }
            }
        }

        // 匹配代理分流规则
        let matchedProxy = active.first { r in
            guard r.isProxy else { return false }
            if r.proxyTargets.isEmpty { return true }
            return r.proxyTargets.contains { target in
                let t = target.trimmingCharacters(in: .whitespaces).lowercased()
                if t == host.lowercased() || (!resolvedIP.isEmpty && t == resolvedIP) { return true }
                if host.lowercased().hasSuffix(".\(t)") { return true }
                if let ipNum, let parsed = IPv4CIDRUtils.parseCIDR(t),
                   IPv4CIDRUtils.contains(ip: ipNum, network: parsed.network, prefixLength: parsed.prefixLength) {
                    return true
                }
                return false
            }
        }

        if let p = matchedProxy, let s = bestStatic {
            return (.warning, "同时命中代理与静态路由（存在重叠）", "代理: \(p.proxyService) \(p.gateway):\(p.proxyPort) · 静态路由: \(s.cidr) → \(s.gateway)", p)
        }
        if let p = matchedProxy {
            return (.ok, "命中代理分流规则 (\(p.proxyService))", "上游代理: \(p.gateway):\(p.proxyPort)", p)
        }
        if let s = bestStatic {
            return (.ok, "命中静态路由 \(s.cidr)", "下一跳: \(s.gateway)\(s.proxyService.isEmpty ? "" : " · 网卡业务: \(s.proxyService)")", nil)
        }
        return (.info, "未命中任何受管规则（走系统默认路由）", "当前已激活规则数: \(active.count)", nil)
    }

    private static func queryKernelRoute(target: String) -> (ok: Bool, summary: String, detail: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/sbin/route")
        proc.arguments = ["-n", "get", target]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            proc.waitUntilExit()
            var iface = "", gw = "", flags = ""
            for line in text.components(separatedBy: .newlines) {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("interface:") { iface = t.replacingOccurrences(of: "interface:", with: "").trimmingCharacters(in: .whitespaces) }
                if t.hasPrefix("gateway:") { gw = t.replacingOccurrences(of: "gateway:", with: "").trimmingCharacters(in: .whitespaces) }
                if t.hasPrefix("flags:") { flags = t.replacingOccurrences(of: "flags:", with: "").trimmingCharacters(in: .whitespaces) }
            }
            if !iface.isEmpty {
                let gwText = gw.isEmpty ? "链路直连" : gw
                return (true, "出口接口 \(iface) → 网关 \(gwText)", flags.isEmpty ? "内核路由表查询成功" : "路由标志: \(flags)")
            }
            return (false, "系统路由表未找到可达路径", text.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return (false, "查询内核路由失败", error.localizedDescription)
        }
    }

    private static func probeEndpoint(targetIP: String, port: UInt16, matchedProxy: RuleDiagSnapshot?, serviceDeviceMap: [String: String]) -> (ok: Bool, summary: String, detail: String, latencyMs: Int?) {
        let dialIP = matchedProxy?.gateway ?? targetIP
        let dialPort = UInt16(matchedProxy?.proxyPort ?? Int(port))
        let boundIf = matchedProxy.flatMap { serviceDeviceMap[$0.proxyService] }
        guard !dialIP.isEmpty, dialPort > 0 else {
            return (false, "缺少有效目标 IP 或端口", "请先确保域名能够正确解析为 IPv4", nil)
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return (false, "创建测试套接字失败", "", nil) }
        defer { Darwin.close(fd) }

        if let iface = boundIf, !iface.isEmpty {
            var idx = if_nametoindex(iface)
            if idx != 0 {
                _ = setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &idx, socklen_t(MemoryLayout<UInt32>.size))
            }
        }
        let origFlags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = dialPort.bigEndian
        inet_pton(AF_INET, dialIP, &addr.sin_addr)

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc < 0 && errno != EINPROGRESS {
            let code = errno
            return (false, "建连失败 (errno=\(code))", String(cString: strerror(code)), nil)
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let prc = poll(&pfd, 1, 3500)
        let ms = max(1, Int((CFAbsoluteTimeGetCurrent() - t0) * 1000))
        if prc <= 0 {
            return (false, "握手超时 (3.5s 无响应)", "目标 \(dialIP):\(dialPort) 不可达或被防火墙丢弃", ms)
        }
        var soErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len)
        if soErr != 0 {
            return (false, "端口拒绝或不可达 (errno=\(soErr))", "\(dialIP):\(dialPort) — \(String(cString: strerror(soErr)))", ms)
        }
        let viaText = boundIf.map { "（经网卡 \($0)）" } ?? ""
        return (true, "TCP 握手成功 (\(ms) ms)", "已成功连通 \(dialIP):\(dialPort)\(viaText)", ms)
    }
}
