//
//  SystemNetworkConfigReader.swift
//  StaticRouteHelper
//
//  基于原生 SystemConfiguration.framework (SCPreferences + SCDynamicStore) 的零子进程只读网络配置查询器
//  及系统代理变更实时监听（500ms 防抖），彻底消除高频 networksetup fork 与 Clash Guard 30s 盲窗。
//

import Foundation
import SystemConfiguration

struct SystemNetworkServiceEntry: Sendable, Equatable {
    let serviceID: String
    let serviceName: String
    let bsdDevice: String
}

enum SystemNetworkConfigReader {
    private static let appID = "com.anran.routepilot.sysconfig" as CFString

    /// 读取当前网络位置下全部已启用的网络服务（严格按 macOS 系统服务优先级排序）
    static func networkServices() -> [SystemNetworkServiceEntry] {
        guard let prefs = SCPreferencesCreate(nil, appID, nil),
              let currentSet = SCNetworkSetCopyCurrent(prefs),
              let rawServices = SCNetworkSetCopyServices(currentSet) as? [SCNetworkService] else {
            return []
        }

        let order = (SCNetworkSetGetServiceOrder(currentSet) as? [String]) ?? []
        var orderRank: [String: Int] = [:]
        for (idx, sid) in order.enumerated() {
            orderRank[sid] = idx
        }

        var entries: [(rank: Int, entry: SystemNetworkServiceEntry)] = []
        for service in rawServices {
            guard SCNetworkServiceGetEnabled(service),
                  let sid = SCNetworkServiceGetServiceID(service) as String?,
                  let name = SCNetworkServiceGetName(service) as String?,
                  !name.isEmpty else {
                continue
            }
            let bsd = (SCNetworkServiceGetInterface(service).flatMap { SCNetworkInterfaceGetBSDName($0) } as String?) ?? ""
            let rank = orderRank[sid] ?? Int.max
            entries.append((rank, SystemNetworkServiceEntry(serviceID: sid, serviceName: name, bsdDevice: bsd)))
        }

        return entries.sorted { $0.rank < $1.rank }.map(\.entry)
    }

    static func listNetworkServices() -> [String] {
        networkServices().map(\.serviceName)
    }

    static func hardwarePortDeviceMap() -> [String: String] {
        var map: [String: String] = [:]
        for entry in networkServices() where !entry.bsdDevice.isEmpty {
            map[entry.serviceName] = entry.bsdDevice
        }
        return map
    }

    static func serviceID(forServiceName serviceName: String) -> String? {
        networkServices().first { $0.serviceName == serviceName }?.serviceID
    }

    /// 零子进程读取指定网络服务的 IPv4 默认网关（Router）
    static func routerGateway(forServiceName serviceName: String) -> String? {
        guard let sid = serviceID(forServiceName: serviceName),
              let store = SCDynamicStoreCreate(nil, appID, nil, nil) else {
            return nil
        }
        for domain in ["State", "Setup"] {
            let key = "\(domain):/Network/Service/\(sid)/IPv4" as CFString
            if let dict = SCDynamicStoreCopyValue(store, key) as? [String: Any],
               let router = dict[kSCPropNetIPv4Router as String] as? String,
               !router.isEmpty {
                return router
            }
        }
        return nil
    }

    /// 零子进程读取指定网络服务当前启用的手动代理端点（HTTP / HTTPS / SOCKS）
    static func enabledManualProxyEndpoint(forServiceName serviceName: String) -> (host: String, port: String)? {
        guard let dict = proxyDictionary(forServiceName: serviceName) else { return nil }
        let specs: [(enable: String, host: String, port: String)] = [
            (kSCPropNetProxiesHTTPEnable as String, kSCPropNetProxiesHTTPProxy as String, kSCPropNetProxiesHTTPPort as String),
            (kSCPropNetProxiesHTTPSEnable as String, kSCPropNetProxiesHTTPSProxy as String, kSCPropNetProxiesHTTPSPort as String),
            (kSCPropNetProxiesSOCKSEnable as String, kSCPropNetProxiesSOCKSProxy as String, kSCPropNetProxiesSOCKSPort as String)
        ]
        for spec in specs {
            if intValue(dict[spec.enable]) == 1,
               let host = dict[spec.host] as? String, !host.isEmpty,
               let port = intValue(dict[spec.port]), port > 0 {
                return (host, String(port))
            }
        }
        return nil
    }

    /// 零子进程读取指定网络服务的自动代理（PAC）状态与 URL
    static func autoProxyInfo(forServiceName serviceName: String) -> (enabled: Bool, url: String)? {
        guard let dict = proxyDictionary(forServiceName: serviceName) else { return nil }
        let enabled = intValue(dict[kSCPropNetProxiesProxyAutoConfigEnable as String]) == 1
        let url = (dict[kSCPropNetProxiesProxyAutoConfigURLString as String] as? String) ?? ""
        return (enabled, url)
    }

    /// 零子进程读取指定网络服务的系统代理绕过列表（ExceptionsList）
    /// 返回 nil 表示未查到该服务的 SCDynamicStore 配置（调用方可降级至 CLI）
    static func proxyBypassDomains(forServiceName serviceName: String) -> [String]? {
        guard let dict = proxyDictionary(forServiceName: serviceName) else { return nil }
        let list = (dict[kSCPropNetProxiesExceptionsList as String] as? [String]) ?? []
        return list.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func proxyDictionary(forServiceName serviceName: String) -> [String: Any]? {
        guard let sid = serviceID(forServiceName: serviceName),
              let store = SCDynamicStoreCreate(nil, appID, nil, nil) else {
            return nil
        }
        for domain in ["Setup", "State"] {
            let key = "\(domain):/Network/Service/\(sid)/Proxies" as CFString
            if let dict = SCDynamicStoreCopyValue(store, key) as? [String: Any] {
                return dict
            }
        }
        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let n = raw as? NSNumber { return n.intValue }
        if let i = raw as? Int { return i }
        if let s = raw as? String { return Int(s) }
        return nil
    }
}

/// 基于 SCDynamicStore 的系统代理变更实时监听（后台队列 + 500ms 防抖 + 1.5s 自写冷却防回声）
final class SystemProxyChangeObserver: @unchecked Sendable {
    private static let selfWriteLock = NSLock()
    private static var lastSelfWriteTimestamp: TimeInterval = 0
    private static let selfWriteCooldown: TimeInterval = 1.5

    /// 标记本应用刚主动写入系统代理绕过列表，1.5s 内忽略 SCDynamicStore 回声事件
    static func markSelfWrite() {
        selfWriteLock.lock()
        lastSelfWriteTimestamp = Date().timeIntervalSince1970
        selfWriteLock.unlock()
    }

    private static func isWithinSelfWriteCooldown() -> Bool {
        selfWriteLock.lock()
        let elapsed = Date().timeIntervalSince1970 - lastSelfWriteTimestamp
        selfWriteLock.unlock()
        return elapsed < selfWriteCooldown
    }

    private let queue = DispatchQueue(label: "com.anran.routepilot.proxy-observer", qos: .utility)
    private let debounceInterval: TimeInterval
    private let onChange: @Sendable () -> Void
    private var store: SCDynamicStore?
    private var debounceWorkItem: DispatchWorkItem?

    init(debounceInterval: TimeInterval = 0.5, onChange: @escaping @Sendable () -> Void) {
        self.debounceInterval = debounceInterval
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    func start() {
        queue.sync {
            guard store == nil else { return }
            var context = SCDynamicStoreContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )
            let callback: SCDynamicStoreCallBack = { _, _, info in
                guard let info else { return }
                let observer = Unmanaged<SystemProxyChangeObserver>.fromOpaque(info).takeUnretainedValue()
                observer.scheduleDebouncedCallback()
            }
            guard let created = SCDynamicStoreCreate(
                nil,
                "com.anran.routepilot.proxy-observer" as CFString,
                callback,
                &context
            ) else {
                return
            }
            let patterns: [CFString] = [
                "State:/Network/Global/Proxies" as CFString,
                "State:/Network/Service/.*/Proxies" as CFString,
                "Setup:/Network/Service/.*/Proxies" as CFString
            ]
            SCDynamicStoreSetNotificationKeys(created, nil, patterns as CFArray)
            SCDynamicStoreSetDispatchQueue(created, queue)
            store = created
        }
    }

    func stop() {
        queue.sync {
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            if let existing = store {
                SCDynamicStoreSetDispatchQueue(existing, nil)
                store = nil
            }
        }
    }

    private func scheduleDebouncedCallback() {
        guard !Self.isWithinSelfWriteCooldown() else { return }
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard !Self.isWithinSelfWriteCooldown() else { return }
            self?.onChange()
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }
}
