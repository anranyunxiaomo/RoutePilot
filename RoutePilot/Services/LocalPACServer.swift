//
//  LocalPACServer.swift
//  StaticRouteHelper
//
//  极轻量本地回环 PAC 服务（优先绑定固定端口 127.0.0.1:57944），保障应用重启后系统缓存的 PAC 地址无缝恢复。
//

import Foundation
import Network

@available(macOS 14, *)
final class LocalPACServer {
    static let shared = LocalPACServer()

    private static let preferredPortDefaultsKey = "localPACServer.preferredPort"
    private static let defaultFixedPort: UInt16 = 57944

    private let queue = DispatchQueue(label: "com.anran.routepilot.pacserver")
    private var listener: NWListener?
    private var scriptsByKey: [String: String] = [:]
    private(set) var port: UInt16 = 0

    private init() {}

    /// 确保本地 PAC HTTP 服务已启动并返回监听端口（优先复用固定端口，端口占用时自动回退动态端口）
    func ensureRunning() throws -> UInt16 {
        if let existing = listener, existing.state == .ready, port > 0 {
            return port
        }

        let savedPort = UInt16(UserDefaults.standard.integer(forKey: Self.preferredPortDefaultsKey))
        let candidatePort = savedPort > 0 ? savedPort : Self.defaultFixedPort

        if let bound = try? startListener(onPort: candidatePort) {
            UserDefaults.standard.set(Int(bound), forKey: Self.preferredPortDefaultsKey)
            return bound
        }

        let fallbackBound = try startListener(onPort: 0)
        UserDefaults.standard.set(Int(fallbackBound), forKey: Self.preferredPortDefaultsKey)
        return fallbackBound
    }

    func setScript(_ script: String, forServiceKey key: String) {
        queue.sync {
            scriptsByKey[key] = script
        }
    }

    private func startListener(onPort targetPort: UInt16) throws -> UInt16 {
        let semaphore = DispatchSemaphore(value: 0)
        var startError: Error?
        var boundPort: UInt16 = 0

        let params = NWParameters.tcp
        let nwPort: NWEndpoint.Port = targetPort > 0 ? (NWEndpoint.Port(rawValue: targetPort) ?? .any) : .any
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        let newListener = try NWListener(using: params)
        newListener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                boundPort = newListener.port?.rawValue ?? 0
                semaphore.signal()
            case .failed(let err):
                startError = err
                semaphore.signal()
            default:
                break
            }
        }
        newListener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }

        newListener.start(queue: queue)
        let waitResult = semaphore.wait(timeout: .now() + 2.0)

        if waitResult == .timedOut {
            newListener.cancel()
            throw NSError(domain: "LocalPACServer", code: -1, userInfo: [NSLocalizedDescriptionKey: "本地 PAC 服务启动超时"])
        }
        if let err = startError {
            newListener.cancel()
            throw err
        }
        guard boundPort > 0 else {
            newListener.cancel()
            throw NSError(domain: "LocalPACServer", code: -2, userInfo: [NSLocalizedDescriptionKey: "本地 PAC 服务未分配有效端口"])
        }

        listener?.cancel()
        listener = newListener
        port = boundPort
        return boundPort
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            var serviceKey = "default"
            if let data, let req = String(data: data, encoding: .utf8),
               let firstLine = req.components(separatedBy: "\r\n").first {
                let parts = firstLine.split(separator: " ")
                if parts.count >= 2 {
                    let pathOnly = String(parts[1]).split(separator: "?").first.map(String.init) ?? ""
                    let clean = pathOnly.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        .replacingOccurrences(of: ".pac", with: "")
                    if !clean.isEmpty { serviceKey = clean }
                }
            }

            let body = self.scriptsByKey[serviceKey] ?? "function FindProxyForURL(url, host) { return \"DIRECT\"; }"
            let bodyData = Data(body.utf8)
            let header = [
                "HTTP/1.1 200 OK",
                "Content-Type: application/x-ns-proxy-autoconfig; charset=utf-8",
                "Content-Length: \(bodyData.count)",
                "Cache-Control: no-store, no-cache, must-revalidate",
                "Connection: close",
                "",
                ""
            ].joined(separator: "\r\n")

            var response = Data(header.utf8)
            response.append(bodyData)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}
