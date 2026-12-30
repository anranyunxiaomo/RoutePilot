//
//  SplitDNSWriter.swift
//  RouteHelper
//
//  特权管理 macOS 原生 /etc/resolver/<domain> 分域 DNS 文件：带唯一托管标识头，严禁误删用户或第三方创建的文件。
//

import Foundation

enum SplitDNSWriter {
    private static let resolverDir = "/etc/resolver"
    private static let markerHeader = "# Managed by StaticRouteHelper (SplitDNS)"
    private static let lock = NSLock()

    static func sync(request: SplitDNSSyncRequest) -> SplitDNSSyncReply {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: resolverDir) {
                try fm.createDirectory(atPath: resolverDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            }

            var desired: [String: [String]] = [:]
            for item in request.entries where item.enabled {
                guard let cleanDomain = sanitizeDomain(item.domain) else { continue }
                let validServers = item.nameservers
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { isValidIPv4($0) }
                guard !validServers.isEmpty else { continue }
                desired[cleanDomain] = validServers
            }

            // 1. 仅清理带本应用托管标识的过期 resolver 文件，绝不误删第三方或手工创建的文件
            if let existingFiles = try? fm.contentsOfDirectory(atPath: resolverDir) {
                for file in existingFiles {
                    let fullPath = "\(resolverDir)/\(file)"
                    guard desired[file] == nil else { continue }
                    if let content = try? String(contentsOfFile: fullPath, encoding: .utf8),
                       content.hasPrefix(markerHeader) {
                        try? fm.removeItem(atPath: fullPath)
                    }
                }
            }

            // 2. 写入或更新当前启用的分域 resolver 文件
            var applied: [String] = []
            for (domain, servers) in desired.sorted(by: { $0.key < $1.key }) {
                let fullPath = "\(resolverDir)/\(domain)"
                // 若存在同名文件且不是本应用托管的，拒绝覆盖防止破坏用户手工配置
                if fm.fileExists(atPath: fullPath),
                   let old = try? String(contentsOfFile: fullPath, encoding: .utf8),
                   !old.hasPrefix(markerHeader) {
                    continue
                }
                var lines = [markerHeader]
                for ns in servers { lines.append("nameserver \(ns)") }
                // 限制单次解析超时为 2 秒，避免内网 DNS 不可达时 mDNSResponder 阻塞 5~15 秒
                lines.append("timeout 2")
                let body = lines.joined(separator: "\n") + "\n"
                try body.write(toFile: fullPath, atomically: true, encoding: .utf8)
                try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fullPath)
                applied.append(domain)
            }

            flushDNSCache()
            return SplitDNSSyncReply(success: true, appliedDomains: applied, errorMessage: nil)
        } catch {
            return SplitDNSSyncReply(success: false, appliedDomains: [], errorMessage: error.localizedDescription)
        }
    }

    /// 严格域名白名单校验，杜绝任何路径穿越或非法字符
    private static func sanitizeDomain(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while s.hasPrefix(".") { s.removeFirst() }
        while s.hasPrefix("*.") { s.removeFirst(2) }
        while s.hasSuffix(".") { s.removeLast() }
        guard !s.isEmpty, s.count <= 253, !s.contains(".."), !s.contains("/") else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return s
    }

    private static func isValidIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let n = Int(part), n >= 0, n <= 255 else { return false }
            return !part.isEmpty
        }
    }

    private static func flushDNSCache() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/dscacheutil")
        proc.arguments = ["-flushcache"]
        try? proc.run()
        proc.waitUntilExit()
    }
}
