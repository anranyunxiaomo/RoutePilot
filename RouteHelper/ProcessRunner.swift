//
//  ProcessRunner.swift
//  com.anran.routepilot.helper
//

import Foundation
import Authorized

enum ProcessRunner {
    static func run_whoami() {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/whoami")
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if let string = String(data: data, encoding: .utf8) {
            NSLog("StaticRouterHelper whoami : " + string)
        }
    }
}

// MARK: - TunProxyManager

/// 由具备 root 权限的 RouteHelper 托管多实例 tun2socks 虚拟网卡进程，绑定物理出口网卡并自动维护目标路由
enum TunProxyManager {
    private struct RunningInstance {
        let spec: TunInstanceSpec
        let process: Process
        var appliedRoutes: [TunRouteTarget]
    }

    private static let lock = NSLock()
    private static var runningInstances: [RunningInstance] = []
    private static var didInitialOrphanCleanup = false

    static func handle(request: TunProxyRequest) -> TunProxyReply {
        lock.lock()
        defer { lock.unlock() }

        // 每次同步前先完整撤回旧路由与旧进程，确保状态幂等收敛
        stopAllLocked()

        if !request.start || request.instances.isEmpty {
            return TunProxyReply(success: true, errorMessage: nil)
        }

        guard FileManager.default.isExecutableFile(atPath: request.binaryPath) else {
            return TunProxyReply(success: false, errorMessage: "未找到可执行的 tun2socks 核心：\(request.binaryPath)")
        }

        for spec in request.instances where !spec.routes.isEmpty {
            if let err = startSingleInstanceLocked(spec: spec, binaryPath: request.binaryPath) {
                stopAllLocked()
                return TunProxyReply(success: false, errorMessage: err)
            }
        }

        return TunProxyReply(success: true, errorMessage: nil)
    }

    /// 启动单个 utun 实例、绑定物理网卡、配置点对点地址并写入目标网段路由
    private static func startSingleInstanceLocked(spec: TunInstanceSpec, binaryPath: String) -> String? {
        let device = spec.device.isEmpty ? "utun88" : spec.device
        let logPath = "/tmp/srh_tun2socks_\(device).log"
        FileManager.default.createFile(atPath: logPath, contents: nil)
        let logHandle = FileHandle(forWritingAtPath: logPath)
        defer { try? logHandle?.close() }

        var args: [String] = [
            "--device", "tun://\(device)",
            "--proxy", spec.proxyURL,
            "--tcp-auto-tuning",
            "--loglevel", "error"
        ]
        // 若解析到在线物理网卡（如 iPhone USB -> en8），强制在内核 Socket 层绑定出口，防 Clash utun 二次劫持与自回环
        if !spec.outboundInterface.isEmpty, if_nametoindex(spec.outboundInterface) != 0 {
            args.append(contentsOf: ["--interface", spec.outboundInterface])
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = args
        process.standardError = logHandle ?? FileHandle.nullDevice
        process.standardOutput = logHandle ?? FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return "启动 tun2socks (\(device)) 失败：\(error.localizedDescription)"
        }

        // 等待虚拟网卡 utun 就绪（最多 2.5 秒）
        var interfaceReady = false
        for _ in 0..<25 {
            if !process.isRunning { break }
            if if_nametoindex(device) != 0 {
                interfaceReady = true
                break
            }
            usleep(100_000)
        }

        guard interfaceReady && process.isRunning else {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            let errStr = (try? String(contentsOfFile: logPath, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return errStr.isEmpty ? "虚拟网卡 \(device) 初始化超时" : "tun2socks 启动失败：\(errStr)"
        }

        // 配置点对点地址并拉起接口
        let ifconfig = Process()
        ifconfig.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        ifconfig.arguments = [device, "inet", spec.localIP, spec.peerIP, "up"]
        ifconfig.standardOutput = FileHandle.nullDevice
        ifconfig.standardError = FileHandle.nullDevice
        do {
            try ifconfig.run()
            ifconfig.waitUntilExit()
            if ifconfig.terminationStatus != 0 {
                process.terminate()
                process.waitUntilExit()
                return "配置虚拟网卡 \(device) 地址失败（exit \(ifconfig.terminationStatus)）"
            }
        } catch {
            process.terminate()
            process.waitUntilExit()
            return "执行 ifconfig 失败：\(error.localizedDescription)"
        }

        var instance = RunningInstance(spec: spec, process: process, appliedRoutes: [])
        for target in spec.routes {
            // 先尝试清理同目标指向本实例对端网关的残留条目
            let preDel = RouteWriteRequest(
                network: target.network,
                mask: target.mask,
                gateway: spec.peerIP,
                gatewayType: .ipAddress,
                add: false
            )
            _ = PFRouteWriter.write(request: preDel)

            let addReq = RouteWriteRequest(
                network: target.network,
                mask: target.mask,
                gateway: spec.peerIP,
                gatewayType: .ipAddress,
                add: true
            )
            let reply = PFRouteWriter.write(request: addReq)
            if reply.success {
                instance.appliedRoutes.append(target)
            } else {
                runningInstances.append(instance)
                return "写入透明代理路由 \(target.network) 失败：\(reply.errorMessage ?? "未知错误")"
            }
        }

        runningInstances.append(instance)
        return nil
    }

    private static func stopAllLocked() {
        for instance in runningInstances {
            for target in instance.appliedRoutes {
                let delReq = RouteWriteRequest(
                    network: target.network,
                    mask: target.mask,
                    gateway: instance.spec.peerIP,
                    gatewayType: .ipAddress,
                    add: false
                )
                _ = PFRouteWriter.write(request: delReq)
            }
            if instance.process.isRunning {
                instance.process.terminate()
                instance.process.waitUntilExit()
            }
        }
        runningInstances.removeAll()

        // 仅在 Helper 首次启动后兜底清理可能残留的孤儿 tun2socks 进程（utun88 ~ utun95）
        if !didInitialOrphanCleanup {
            didInitialOrphanCleanup = true
            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-f", "tun2socks.*utun(8[89]|9[0-5])"]
            pkill.standardOutput = FileHandle.nullDevice
            pkill.standardError = FileHandle.nullDevice
            try? pkill.run()
            pkill.waitUntilExit()
        }
    }

    /// 特权执行 networksetup -ordernetworkservices，将指定主出口网卡置顶
    static func handleServiceOrder(request: ServiceOrderRequest) -> ServiceOrderReply {
        let services = request.orderedServices.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !services.isEmpty else {
            return ServiceOrderReply(success: false, errorMessage: "网络服务列表为空")
        }
        let result = runNetworkSetupPrivileged(["-ordernetworkservices"] + services)
        return ServiceOrderReply(success: result.success, errorMessage: result.errorMessage)
    }

    /// 特权执行 networksetup -setproxybypassdomains，解决非管理员账户写入失败
    static func handleProxyBypass(request: ProxyBypassRequest) -> ProxyBypassReply {
        let service = request.service.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !service.isEmpty,
              !service.hasPrefix("-"),
              service.rangeOfCharacter(from: .controlCharacters) == nil else {
            return ProxyBypassReply(success: false, errorMessage: "非法的网络服务名称")
        }

        let allowedTokenChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.*-:/<>")
        let cleaned = request.domains
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for token in cleaned {
            guard !token.hasPrefix("-"),
                  token.unicodeScalars.allSatisfy({ allowedTokenChars.contains($0) }) else {
                return ProxyBypassReply(success: false, errorMessage: "包含非法绕过域名/网段：\(token)")
            }
        }

        let args = ["-setproxybypassdomains", service] + (cleaned.isEmpty ? ["Empty"] : cleaned)
        let result = runNetworkSetupPrivileged(args)
        return ProxyBypassReply(success: result.success, errorMessage: result.errorMessage)
    }

    private static func runNetworkSetupPrivileged(_ args: [String]) -> (success: Bool, errorMessage: String?) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        do {
            try proc.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return (true, nil)
            }
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (false, errText.isEmpty ? "networksetup 返回错误码 \(proc.terminationStatus)" : errText)
        } catch {
            return (false, error.localizedDescription)
        }
    }
}
