//
//  RouteEditSheet.swift
//  StaticRouteHelper
//
//  Dinggao 建筑卡片 × Liquid Glass 控件的新建/编辑路由与分流规则弹窗。
//

import SwiftUI
import SwiftData

@available(macOS 14, *)
struct RouteEditSheet: View {
    let existingRule: RouteRule?
    let preselectedGroup: RouteGroup?
    let preselectedService: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var routerService: RouterService
    @EnvironmentObject private var persistenceAlert: PersistenceAlertController
    @ObservedObject private var serviceManager = NetworkServiceManager.shared

    @Query(sort: \RouteGroup.sortOrder) private var allGroups: [RouteGroup]
    @Query private var allRules: [RouteRule]

    @State private var mode: ForwardRuleMode = .route
    @State private var network: String = ""
    @State private var prefixLength: Int = 24
    @State private var gatewayType: GatewayType = .ipAddress
    @State private var gateway: String = ""
    @State private var selectedService: String = OutboundPickerSection.customServiceTag
    @State private var proxyHost: String = "172.20.10.1"
    @State private var proxyPortText: String = "1082"
    @State private var proxyHTTP: Bool = true
    @State private var proxyHTTPS: Bool = true
    @State private var proxySOCKS: Bool = true
    @State private var proxyTargets: String = ""
    @State private var selectedGroupIDs: Set<UUID> = []
    @State private var autoActivate: Bool = false

    @State private var commandInput: String = ""
    @State private var commandParseMessage: String? = nil
    @State private var commandParseSuccess: Bool = false
    @State private var networkError: String? = nil
    @State private var gatewayError: String? = nil

    private var isEditing: Bool { existingRule != nil }
    private var wasActive: Bool { existingRule?.isActive ?? false }

    private var prefixLengthError: String? {
        RouteValidator.isValidPrefixLength(prefixLength) ? nil : String(localized: "route.edit.field.prefix_error")
    }

    private var parsedProxyTargets: [String] {
        proxyTargets.components(separatedBy: CharacterSet(charactersIn: ",;\n\r"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private var proxyTargetsError: String? {
        guard mode == .proxy else { return nil }
        if parsedProxyTargets.isEmpty { return "请填写定向目标网段或域名（不支持全局代理）" }
        return parsedProxyTargets.contains("0.0.0.0/0") ? "禁止填写 0.0.0.0/0 全局路由，请指定具体内网网段" : nil
    }
    private var isFormValid: Bool {
        if mode == .proxy {
            return proxyTargetsError == nil && !selectedService.isEmpty && selectedService != OutboundPickerSection.customServiceTag
                && !proxyHost.trimmingCharacters(in: .whitespaces).isEmpty
                && (Int(proxyPortText.trimmingCharacters(in: .whitespaces)).map { $0 > 0 && $0 <= 65535 } ?? false)
                && (proxyHTTP || proxyHTTPS || proxySOCKS)
        }
        return networkError == nil && gatewayError == nil && prefixLengthError == nil
            && !network.trimmingCharacters(in: .whitespaces).isEmpty && !gateway.trimmingCharacters(in: .whitespaces).isEmpty
    }

    init(existingRule: RouteRule?, preselectedGroup: RouteGroup?, preselectedService: String? = nil, prefilledTarget: String? = nil) {
        self.existingRule = existingRule
        self.preselectedGroup = preselectedGroup
        self.preselectedService = preselectedService
        if let rule = existingRule {
            _mode = State(initialValue: rule.isProxyRule ? .proxy : .route)
            _network = State(initialValue: rule.isProxyRule ? "" : rule.network); _prefixLength = State(initialValue: rule.prefixLength)
            _gatewayType = State(initialValue: rule.gatewayType); _gateway = State(initialValue: rule.gateway)
            _selectedService = State(initialValue: rule.proxyService.isEmpty ? OutboundPickerSection.customServiceTag : rule.proxyService)
            _proxyHost = State(initialValue: rule.isProxyRule ? rule.gateway : "172.20.10.1"); _proxyPortText = State(initialValue: String(rule.proxyPort))
            _proxyHTTP = State(initialValue: rule.proxyUsesHTTP); _proxyHTTPS = State(initialValue: rule.proxyUsesHTTPS); _proxySOCKS = State(initialValue: rule.proxyUsesSOCKS)
            _proxyTargets = State(initialValue: rule.proxyTargets); _selectedGroupIDs = State(initialValue: Set(rule.groups.map(\.id))); _autoActivate = State(initialValue: rule.autoActivate)
        } else {
            if let preselectedGroup { _selectedGroupIDs = State(initialValue: [preselectedGroup.id]) }
            if let preselectedService, !preselectedService.isEmpty { _selectedService = State(initialValue: preselectedService) }
            if let target = prefilledTarget, !target.isEmpty {
                if let cidr = IPv4CIDRUtils.parseCIDR(target) {
                    _network = State(initialValue: cidr.network); _prefixLength = State(initialValue: cidr.prefixLength); _proxyTargets = State(initialValue: "\(cidr.network)/\(cidr.prefixLength)")
                } else {
                    _mode = State(initialValue: .proxy); _proxyTargets = State(initialValue: target)
                }
            }
        }
    }

    var body: some View {
        ZStack {
            ArchitecturalGridBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    RouteEditQuickCommandSection(
                        commandInput: $commandInput,
                        parseMessage: commandParseMessage,
                        parseSuccess: commandParseSuccess,
                        onParse: applyParsedCommand
                    )
                    RouteEditDestinationSection(
                        mode: $mode, network: $network, prefixLength: $prefixLength,
                        proxyTargets: $proxyTargets, networkError: networkError,
                        prefixLengthError: prefixLengthError,
                        proxyTargetsError: proxyTargetsError,
                        showHTTPOnlyTunHint: mode == .proxy && !proxySOCKS && parsedProxyTargets.contains { IPv4CIDRUtils.parseCIDR($0) != nil },
                        onValidateNetwork: validateNetwork
                    )
                    .onChange(of: mode) { _, nextMode in handleModeSwitch(to: nextMode) }

                    OutboundPickerSection(
                        mode: mode, selectedService: $selectedService, gatewayType: $gatewayType,
                        gateway: $gateway, gatewayError: gatewayError, proxyHost: $proxyHost,
                        proxyPortText: $proxyPortText, proxyHTTP: $proxyHTTP, proxyHTTPS: $proxyHTTPS,
                        proxySOCKS: $proxySOCKS, onServiceChanged: applySelectedServiceDefaults
                    )
                    .onChange(of: gateway) { _, _ in validateGateway() }
                    .onChange(of: gatewayType) { _, _ in validateGateway() }

                    RouteEditOptionsSection(
                        allGroups: allGroups, selectedGroupIDs: $selectedGroupIDs,
                        autoActivate: $autoActivate, commandPreview: commandPreview
                    )
                    RouteConflictNoticeSection(
                        mode: mode, network: network, prefixLength: prefixLength,
                        proxyTargets: proxyTargets, excludingRuleID: existingRule?.id, allRules: allRules
                    )
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                RouteEditSheetHeader(isEditing: isEditing, mode: mode)
                Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Rectangle().fill(RouterTheme.hairlineBorder).frame(height: 0.75)
                LiquidGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Spacer()
                        Button(String(localized: "route.edit.button.cancel")) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(LiquidGlassButtonStyle(compact: true))
                        Button(isEditing ? String(localized: "route.edit.button.save") : String(localized: "route.edit.button.add")) { save() }
                            .keyboardShortcut(.defaultAction).buttonStyle(LiquidGlassButtonStyle(prominent: true, compact: true)).disabled(!isFormValid)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 11).background(RouterTheme.stageHeader)
            }
        }
        .frame(width: 560, height: 570)
        .persistenceFailureAlert(persistenceAlert)
        .onAppear(perform: initializeServiceSelection)
    }

    private var commandPreview: String? {
        if mode == .proxy {
            guard !selectedService.isEmpty, selectedService != OutboundPickerSection.customServiceTag else { return nil }
            let h = proxyHost.trimmingCharacters(in: .whitespaces)
            let p = proxyPortText.trimmingCharacters(in: .whitespaces)
            guard !h.isEmpty, !p.isEmpty, proxyTargetsError == nil else { return nil }
            let label = serviceManager.displayLabel(forService: selectedService)
            let hasIP = parsedProxyTargets.contains { IPv4CIDRUtils.parseCIDR($0) != nil }
            let hasDomain = parsedProxyTargets.contains { IPv4CIDRUtils.parseCIDR($0) == nil }
            let kind = (hasIP && hasDomain) ? "TUN + PAC" : (hasIP ? "TUN 分流" : "PAC 分流")
            return "等效策略: \(kind) [\(label)] → \(h):\(p)"
        }
        let net = network.trimmingCharacters(in: .whitespaces)
        let gw = gateway.trimmingCharacters(in: .whitespaces)
        guard !net.isEmpty, !gw.isEmpty else { return nil }
        let normNet = IPv4CIDRUtils.normalizeNetwork(ip: net, prefixLength: prefixLength)?.network ?? net
        return "等效命令: sudo route -n add -net \(normNet)/\(prefixLength) \(gatewayType == .ipAddress ? "" : "-interface ")\(gw)"
    }

    private func initializeServiceSelection() {
        serviceManager.refresh()
        if !isEditing {
            let targetSvc = preselectedService
                ?? serviceManager.profiles.first(where: \.isOnline)?.serviceName
                ?? serviceManager.profiles.first?.serviceName
            if let svc = targetSvc {
                selectedService = svc
                if let prof = serviceManager.profiles.first(where: { $0.serviceName == svc }) { applySelectedServiceDefaults(prof) }
            }
        } else if mode == .route, selectedService == OutboundPickerSection.customServiceTag {
            if let matched = serviceManager.profiles.first(where: {
                (gatewayType == .interface && $0.bsdDevice == gateway) || (gatewayType == .ipAddress && !$0.routerGateway.isEmpty && $0.routerGateway == gateway)
            }) {
                selectedService = matched.serviceName
            }
        }
    }

    private func handleModeSwitch(to nextMode: ForwardRuleMode) {
        if nextMode == .proxy {
            if selectedService == OutboundPickerSection.customServiceTag {
                selectedService = serviceManager.profiles.first(where: \.isOnline)?.serviceName ?? serviceManager.profiles.first?.serviceName ?? "Wi-Fi"
            }
            if proxyTargets.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !network.trimmingCharacters(in: .whitespaces).isEmpty {
                proxyTargets = "\(network.trimmingCharacters(in: .whitespaces))/\(prefixLength)"
            }
        }
    }

    private func applySelectedServiceDefaults(_ profile: NetworkServiceProfile?) {
        guard let profile else { return }
        if mode == .route {
            if gatewayType == .interface, !profile.bsdDevice.isEmpty { gateway = profile.bsdDevice }
            else if gatewayType == .ipAddress, !profile.routerGateway.isEmpty { gateway = profile.routerGateway }
            validateGateway()
        } else if !profile.routerGateway.isEmpty {
            proxyHost = profile.routerGateway
        }
    }

    private func applyParsedCommand() {
        guard let parsed = parseRuleCommand(commandInput) else {
            commandParseSuccess = false; commandParseMessage = String(localized: "route.edit.command_parse.failed"); return
        }
        switch parsed {
        case .route(let r):
            mode = .route; network = r.network; prefixLength = r.prefixLength; gatewayType = r.gatewayType; gateway = r.gateway
            validateNetwork(); validateGateway()
        case .proxy(let p):
            mode = .proxy; selectedService = p.service; proxyHost = p.host; proxyPortText = String(p.port)
            proxyHTTP = p.protocols.contains("http"); proxyHTTPS = p.protocols.contains("https"); proxySOCKS = p.protocols.contains("socks")
        }
        commandParseSuccess = true; commandParseMessage = String(localized: "route.edit.command_parse.success")
    }

    private func validateNetwork() {
        let trimmed = network.trimmingCharacters(in: .whitespaces)
        networkError = trimmed.isEmpty || RouteValidator.isValidIPv4(trimmed) ? nil : String(localized: "route.edit.field.network_error")
    }

    private func validateGateway() {
        let trimmed = gateway.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { gatewayError = nil; return }
        gatewayError = gatewayType == .ipAddress
            ? (RouteValidator.isValidIPv4(trimmed) ? nil : String(localized: "route.edit.gateway.ip_error"))
            : (RouteValidator.isValidGatewayOrInterface(trimmed) ? nil : String(localized: "route.edit.gateway.interface_error"))
    }

    private func save() {
        let selectedGroups = allGroups.filter { selectedGroupIDs.contains($0.id) }
        let boundSvc = (selectedService == OutboundPickerSection.customServiceTag) ? "" : selectedService.trimmingCharacters(in: .whitespaces)
        let protos = [proxyHTTP ? "http" : nil, proxyHTTPS ? "https" : nil, proxySOCKS ? "socks" : nil].compactMap { $0 }.joined(separator: ",")
        let parsedPort = Int(proxyPortText.trimmingCharacters(in: .whitespaces)) ?? 1082
        let rawNet = network.trimmingCharacters(in: .whitespaces)
        let normNet = IPv4CIDRUtils.normalizeNetwork(ip: rawNet, prefixLength: prefixLength)?.network ?? rawNet

        let finalNetwork = (mode == .proxy) ? boundSvc : normNet
        let finalGateway = (mode == .proxy) ? proxyHost.trimmingCharacters(in: .whitespaces) : gateway.trimmingCharacters(in: .whitespaces)
        let finalTargets = proxyTargets.trimmingCharacters(in: .whitespacesAndNewlines)

        if let rule = existingRule {
            let snapshot = allRules
            Task { @MainActor in
                if wasActive { try? await routerService.deactivateRoute(rule, allRules: snapshot) }
                rule.ruleKindRaw = mode.rawValue; rule.network = finalNetwork; rule.prefixLength = (mode == .proxy) ? 32 : prefixLength
                rule.gatewayType = (mode == .proxy) ? .ipAddress : gatewayType; rule.gateway = finalGateway; rule.autoActivate = autoActivate
                rule.proxyService = boundSvc; rule.proxyPort = parsedPort; rule.proxyProtocolsRaw = protos; rule.proxyTargets = finalTargets
                syncGroups(for: rule, selected: selectedGroups)
                guard persistenceAlert.save(modelContext, operation: "RouteEditSheet.edit") else { return }
                if wasActive { try? await routerService.activateRoute(rule, allRules: snapshot) }
                dismiss()
            }
        } else {
            let rule = RouteRule(
                network: finalNetwork, prefixLength: (mode == .proxy) ? 32 : prefixLength,
                gatewayType: (mode == .proxy) ? .ipAddress : gatewayType, gateway: finalGateway,
                isActive: false, autoActivate: autoActivate, ruleKindRaw: mode.rawValue,
                proxyService: boundSvc, proxyPort: parsedPort, proxyProtocolsRaw: protos,
                proxyTargets: finalTargets, groups: selectedGroups
            )
            modelContext.insert(rule)
            for group in selectedGroups { group.routes.append(rule) }
            guard persistenceAlert.save(modelContext, operation: "RouteEditSheet.add") else { return }
            dismiss()
        }
    }

    private func syncGroups(for rule: RouteRule, selected: [RouteGroup]) {
        for oldGroup in rule.groups where !selectedGroupIDs.contains(oldGroup.id) { oldGroup.routes.removeAll { $0.id == rule.id } }
        for newGroup in selected where !rule.groups.contains(where: { $0.id == newGroup.id }) { newGroup.routes.append(rule) }
        rule.groups = selected
    }
}
