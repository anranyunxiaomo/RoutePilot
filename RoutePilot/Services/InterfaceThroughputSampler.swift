//
//  InterfaceThroughputSampler.swift
//  StaticRouteHelper
//
//  基于 macOS 原生 sysctl(NET_RT_IFLIST2) 64 位网卡计数器（if_data64）的零子进程、零后台空转接口速率采样器。
//  仅采集物理网卡 (en*) 与受管隧道 (utun88~95)，支持引用计数 + App 切后台/隐藏立即停表。
//

import AppKit
import Combine
import Darwin
import Foundation

struct InterfaceRate: Equatable, Sendable {
    let rxBps: UInt64
    let txBps: UInt64
    let totalRx: UInt64
    let totalTx: UInt64

    var isActive: Bool { rxBps > 0 || txBps > 0 }
}

@available(macOS 14, *)
@MainActor
final class InterfaceThroughputSampler: ObservableObject {
    static let shared = InterfaceThroughputSampler()

    private nonisolated static let managedTunNames: Set<String> = Set((88..<96).map { "utun\($0)" })

    @Published private(set) var ratesByInterface: [String: InterfaceRate] = [:]

    private var retainCount: Int = 0
    private var isAppActive: Bool = true
    private var samplingTask: Task<Void, Never>?
    private var previousCounters: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var previousTime: CFAbsoluteTime?
    private var lifecycleCancellables = Set<AnyCancellable>()

    private init() {
        isAppActive = NSApp?.isActive ?? true
        let nc = NotificationCenter.default
        nc.publisher(for: NSApplication.didResignActiveNotification)
            .merge(with: nc.publisher(for: NSApplication.didHideNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isAppActive else { return }
                self.isAppActive = false
                self.stopSamplingLoop()
            }
            .store(in: &lifecycleCancellables)

        nc.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, !self.isAppActive else { return }
                self.isAppActive = true
                if self.retainCount > 0, self.samplingTask == nil {
                    self.startSamplingLoop()
                }
            }
            .store(in: &lifecycleCancellables)
    }

    /// 增加采样引用计数；仅在 App 处于前台且尚未启动时开启 1.5s 后台按需采样
    func retainSampling() {
        retainCount += 1
        guard isAppActive, samplingTask == nil else { return }
        startSamplingLoop()
    }

    /// 减少采样引用计数；归零时立即取消后台采样任务，彻底避免后台空转
    func releaseSampling() {
        retainCount = max(0, retainCount - 1)
        guard retainCount == 0 else { return }
        stopSamplingLoop()
    }

    private func stopSamplingLoop() {
        samplingTask?.cancel()
        samplingTask = nil
        previousCounters.removeAll()
        previousTime = nil
        if !ratesByInterface.isEmpty {
            ratesByInterface = [:]
        }
    }

    private func startSamplingLoop() {
        samplingTask = Task { [weak self] in
            // 首次先采集基线，不显示假峰值
            let initial = await Task.detached(priority: .utility) { Self.readInterfaceCounters64() }.value
            guard !Task.isCancelled, let self else { return }
            self.previousCounters = initial
            self.previousTime = CFAbsoluteTimeGetCurrent()

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { break }
                let now = CFAbsoluteTimeGetCurrent()
                let current = await Task.detached(priority: .utility) { Self.readInterfaceCounters64() }.value
                guard !Task.isCancelled else { break }

                let dt = max(0.1, now - (self.previousTime ?? now))
                var nextRates: [String: InterfaceRate] = [:]
                for (iface, counters) in current {
                    let prev = self.previousCounters[iface]
                    let deltaRx: UInt64 = (prev != nil && counters.rx >= prev!.rx) ? (counters.rx - prev!.rx) : 0
                    let deltaTx: UInt64 = (prev != nil && counters.tx >= prev!.tx) ? (counters.tx - prev!.tx) : 0
                    nextRates[iface] = InterfaceRate(
                        rxBps: UInt64(Double(deltaRx) / dt),
                        txBps: UInt64(Double(deltaTx) / dt),
                        totalRx: counters.rx,
                        totalTx: counters.tx
                    )
                }

                self.previousCounters = current
                self.previousTime = now
                // 仅当受管接口集合或瞬时速率 (rxBps, txBps) 实际变化时发布，避免全为 0 B/s 时无效重绘
                if Self.hasRateChanged(old: self.ratesByInterface, new: nextRates) {
                    self.ratesByInterface = nextRates
                }
            }
        }
    }

    private static func hasRateChanged(old: [String: InterfaceRate], new: [String: InterfaceRate]) -> Bool {
        guard old.count == new.count else { return true }
        for (iface, nextRate) in new {
            guard let prevRate = old[iface],
                  prevRate.rxBps == nextRate.rxBps,
                  prevRate.txBps == nextRate.txBps else {
                return true
            }
        }
        return false
    }

    private nonisolated static func isMonitoredInterface(_ name: String) -> Bool {
        name.hasPrefix("en") || managedTunNames.contains(name)
    }

    /// 通过 sysctl(NET_RT_IFLIST2) 读取 64 位 if_data64 收发字节数，仅保留物理口 (en*) 与受管隧道 (utun88~95)
    nonisolated static func readInterfaceCounters64() -> [String: (rx: UInt64, tx: UInt64)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length: size_t = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [:] }

        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0, length > 0 else { return [:] }

        var result: [String: (rx: UInt64, tx: UInt64)] = [:]
        let hdrSize = MemoryLayout<if_msghdr>.size
        let hdr2Size = MemoryLayout<if_msghdr2>.size
        var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))

        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + hdrSize <= length {
                let hdr = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let msgLen = Int(hdr.ifm_msglen)
                guard msgLen > 0, offset + msgLen <= length else { break }

                if Int32(hdr.ifm_type) == RTM_IFINFO2, offset + hdr2Size <= length {
                    let msg2 = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    nameBuf[0] = 0
                    if if_indextoname(UInt32(msg2.ifm_index), &nameBuf) != nil {
                        let name = String(cString: nameBuf)
                        if isMonitoredInterface(name) {
                            result[name] = (rx: msg2.ifm_data.ifi_ibytes, tx: msg2.ifm_data.ifi_obytes)
                        }
                    }
                }
                offset += msgLen
            }
        }
        return result
    }

    /// 格式化实时速率（如 0 B/s、12.4 KB/s、1.8 MB/s）
    nonisolated static func formatRate(_ bps: UInt64) -> String {
        "\(formatBytes(bps))/s"
    }

    /// 格式化累计流量字节数（如 0 B、12.4 KB、1.8 MB、2.35 GB）
    nonisolated static func formatBytes(_ bytes: UInt64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024.0
        if mb < 1024.0 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024.0)
    }
}
