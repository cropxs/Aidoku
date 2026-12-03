//
//  DomainRecorder.swift
//  Aidoku
//
//  Passively records unique HTTP/HTTPS request hosts when enabled by the user
//  and exports deduplicated domains or proxy routing rules.
//

import Foundation
import ObjectiveC.runtime

struct RecordedDomainEntry: Codable, Hashable, Identifiable, Sendable {
    var id: String { host }
    let host: String
    var firstSeen: Date
    var lastSeen: Date
    var hitCount: Int
}

enum DomainExportFormat: String, CaseIterable, Identifiable, Sendable {
    case plainHosts
    case clashDomain
    case clashSuffix
    case ruleListDomain
    case ruleListSuffix

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
            case .plainHosts:
                return "txt"
            case .clashDomain, .clashSuffix:
                return "yaml"
            case .ruleListDomain, .ruleListSuffix:
                return "list"
        }
    }

    var fileName: String {
        switch self {
            case .plainHosts:
                return "aidoku_domains.txt"
            case .clashDomain:
                return "aidoku_clash_domain.yaml"
            case .clashSuffix:
                return "aidoku_clash_suffix.yaml"
            case .ruleListDomain:
                return "aidoku_rules_domain.list"
            case .ruleListSuffix:
                return "aidoku_rules_suffix.list"
        }
    }

    var title: String {
        switch self {
            case .plainHosts:
                return NSLocalizedString("DOMAIN_EXPORT_PLAIN")
            case .clashDomain:
                return NSLocalizedString("DOMAIN_EXPORT_CLASH_DOMAIN")
            case .clashSuffix:
                return NSLocalizedString("DOMAIN_EXPORT_CLASH_SUFFIX")
            case .ruleListDomain:
                return NSLocalizedString("DOMAIN_EXPORT_LIST_DOMAIN")
            case .ruleListSuffix:
                return NSLocalizedString("DOMAIN_EXPORT_LIST_SUFFIX")
        }
    }
}

final class DomainRecorder: @unchecked Sendable {
    static let shared = DomainRecorder()

    static let enabledDefaultsKey = "Advanced.recordDomains"
    static let notificationName = Notification.Name("DomainRecorder.didChange")

    private static let storageUrl = FileManager.default.applicationSupportDirectory
        .appendingPathComponent("recorded_domains.json")

    private static let multiLevelSuffixes: Set<String> = [
        "co.jp", "ne.jp", "or.jp", "ac.jp", "ad.jp", "ed.jp", "go.jp",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
        "com.tw", "org.tw", "net.tw", "com.hk", "org.hk", "net.hk",
        "co.uk", "org.uk", "me.uk", "ac.uk", "co.kr", "ne.kr", "or.kr",
        "com.au", "net.au", "org.au", "com.br", "com.sg", "com.my"
    ]

    private let lock = NSLock()
    private let saveQueue = DispatchQueue(label: "app.aidoku.domainRecorder.io", qos: .utility)

    private var cachedEnabled: Bool
    private var entriesByHost: [String: RecordedDomainEntry] = [:]
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var pendingNotifyWorkItem: DispatchWorkItem?

    private init() {
        cachedEnabled = UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        if
            let data = try? Data(contentsOf: Self.storageUrl),
            let decoded = try? JSONDecoder().decode([RecordedDomainEntry].self, from: data)
        {
            var map: [String: RecordedDomainEntry] = [:]
            for entry in decoded {
                let normalized = Self.normalizeHost(entry.host)
                guard !normalized.isEmpty else { continue }
                if var existing = map[normalized] {
                    existing.firstSeen = min(existing.firstSeen, entry.firstSeen)
                    existing.lastSeen = max(existing.lastSeen, entry.lastSeen)
                    existing.hitCount += entry.hitCount
                    map[normalized] = existing
                } else {
                    map[normalized] = RecordedDomainEntry(
                        host: normalized,
                        firstSeen: entry.firstSeen,
                        lastSeen: entry.lastSeen,
                        hitCount: entry.hitCount
                    )
                }
            }
            entriesByHost = map
        }
    }

    var isEnabled: Bool {
        get {
            lock.lock()
            let value = cachedEnabled
            lock.unlock()
            return value
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledDefaultsKey)
            lock.lock()
            cachedEnabled = newValue
            lock.unlock()
            postChangeNotificationImmediately()
        }
    }

    func syncEnabledFromDefaults() {
        let defaultsValue = UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        lock.lock()
        let changed = cachedEnabled != defaultsValue
        cachedEnabled = defaultsValue
        lock.unlock()
        if changed {
            postChangeNotificationImmediately()
        }
    }

    func record(url: URL?) {
        guard let url else { return }
        if let scheme = url.scheme?.lowercased(), scheme != "http" && scheme != "https" {
            return
        }
        record(host: url.host)
    }

    func record(host rawHost: String?) {
        lock.lock()
        guard cachedEnabled else {
            lock.unlock()
            return
        }
        guard let rawHost else {
            lock.unlock()
            return
        }
        let host = Self.normalizeHost(rawHost)
        guard !host.isEmpty else {
            lock.unlock()
            return
        }

        let now = Date()
        if var existing = entriesByHost[host] {
            existing.lastSeen = now
            existing.hitCount += 1
            entriesByHost[host] = existing
        } else {
            entriesByHost[host] = RecordedDomainEntry(
                host: host,
                firstSeen: now,
                lastSeen: now,
                hitCount: 1
            )
        }
        schedulePersistAndNotifyLocked()
        lock.unlock()
    }

    func allEntries(sortedByHost: Bool = true) -> [RecordedDomainEntry] {
        lock.lock()
        let values = Array(entriesByHost.values)
        lock.unlock()

        if sortedByHost {
            return values.sorted { $0.host.localizedCaseInsensitiveCompare($1.host) == .orderedAscending }
        } else {
            return values.sorted { $0.lastSeen > $1.lastSeen }
        }
    }

    func allHosts() -> [String] {
        lock.lock()
        let hosts = Array(entriesByHost.keys)
        lock.unlock()
        return hosts.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func rootDomains() -> [String] {
        let hosts = allHosts()
        var uniqueRoots: Set<String> = []
        for host in hosts {
            uniqueRoots.insert(Self.extractRootDomain(from: host))
        }
        return uniqueRoots.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var count: Int {
        lock.lock()
        let total = entriesByHost.count
        lock.unlock()
        return total
    }

    func removeHost(_ host: String) {
        let normalized = Self.normalizeHost(host)
        lock.lock()
        entriesByHost.removeValue(forKey: normalized)
        let snapshot = Array(entriesByHost.values)
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        lock.unlock()

        persist(snapshot)
        postChangeNotificationImmediately()
    }

    func clearAll() {
        lock.lock()
        entriesByHost.removeAll()
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        lock.unlock()

        persist([])
        postChangeNotificationImmediately()
    }

    func exportText(format: DomainExportFormat) -> String {
        let hosts = allHosts()
        let roots = rootDomains()

        switch format {
            case .plainHosts:
                return hosts.joined(separator: "\n")

            case .clashDomain:
                var lines = ["payload:"]
                lines.append(contentsOf: hosts.map { "  - DOMAIN,\($0)" })
                return lines.joined(separator: "\n")

            case .clashSuffix:
                var lines = ["payload:"]
                lines.append(contentsOf: roots.map { Self.clashRuleLine(forRoot: $0) })
                return lines.joined(separator: "\n")

            case .ruleListDomain:
                return hosts.map { "DOMAIN,\($0)" }.joined(separator: "\n")

            case .ruleListSuffix:
                return roots.map { Self.listRuleLine(forRoot: $0) }.joined(separator: "\n")
        }
    }

    func exportFile(format: DomainExportFormat) -> URL? {
        let content = exportText(format: format)
        guard !content.isEmpty else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(format.fileName)
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            LogManager.logger.error("DomainRecorder.exportFile: \(error.localizedDescription)")
            return nil
        }
    }

    private func schedulePersistAndNotifyLocked() {
        pendingSaveWorkItem?.cancel()
        let saveItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let snapshot = Array(self.entriesByHost.values)
            self.pendingSaveWorkItem = nil
            self.lock.unlock()
            self.persist(snapshot)
        }
        pendingSaveWorkItem = saveItem
        saveQueue.asyncAfter(deadline: .now() + 0.8, execute: saveItem)

        if pendingNotifyWorkItem == nil {
            let notifyItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.pendingNotifyWorkItem = nil
                self.lock.unlock()
                NotificationCenter.default.post(name: Self.notificationName, object: nil)
            }
            pendingNotifyWorkItem = notifyItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: notifyItem)
        }
    }

    private func postChangeNotificationImmediately() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.notificationName, object: nil)
        }
    }

    private func persist(_ entries: [RecordedDomainEntry]) {
        let sorted = entries.sorted { $0.host < $1.host }
        Self.storageUrl.deletingLastPathComponent().createDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(sorted) {
            try? data.write(to: Self.storageUrl, options: .atomic)
        }
    }

    static func normalizeHost(_ rawHost: String) -> String {
        var host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n."))
            .lowercased()
        if let colonIndex = host.firstIndex(of: ":"), !host.contains("]") {
            host = String(host[..<colonIndex])
        }
        guard !host.isEmpty else { return "" }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "0.0.0.0" {
            return ""
        }
        return host
    }

    static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            if let value = Int(part), value >= 0, value <= 255 {
                return true
            }
            return false
        }
    }

    static func extractRootDomain(from host: String) -> String {
        if isIPAddress(host) {
            return host
        }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return host }
        let lastTwo = "\(labels[labels.count - 2]).\(labels[labels.count - 1])"
        if labels.count >= 3 && multiLevelSuffixes.contains(lastTwo) {
            return "\(labels[labels.count - 3]).\(lastTwo)"
        }
        return lastTwo
    }

    private static func clashRuleLine(forRoot root: String) -> String {
        if isIPAddress(root) {
            return "  - IP-CIDR,\(root)/32,no-resolve"
        }
        return "  - DOMAIN-SUFFIX,\(root)"
    }

    private static func listRuleLine(forRoot root: String) -> String {
        if isIPAddress(root) {
            return "IP-CIDR,\(root)/32,no-resolve"
        }
        return "DOMAIN-SUFFIX,\(root)"
    }
}

final class DomainRecorderURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        DomainRecorder.shared.record(url: request.url)
        return false
    }

    override class func canInit(with task: URLSessionTask) -> Bool {
        DomainRecorder.shared.record(url: task.currentRequest?.url ?? task.originalRequest?.url)
        return false
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {}

    override func stopLoading() {}
}

enum DomainRecorderInstaller {
    private static let didInstall: Bool = {
        URLProtocol.registerClass(DomainRecorderURLProtocol.self)
        swizzleConfigurationClassProperty(
            selector: #selector(getter: URLSessionConfiguration.default),
            replacement: #selector(getter: URLSessionConfiguration.aidoku_default)
        )
        swizzleConfigurationClassProperty(
            selector: #selector(getter: URLSessionConfiguration.ephemeral),
            replacement: #selector(getter: URLSessionConfiguration.aidoku_ephemeral)
        )
        return true
    }()

    static func install() {
        _ = didInstall
    }

    private static func swizzleConfigurationClassProperty(selector: Selector, replacement: Selector) {
        guard
            let metaClass: AnyClass = object_getClass(URLSessionConfiguration.self),
            let originalMethod = class_getClassMethod(metaClass, selector),
            let swizzledMethod = class_getClassMethod(metaClass, replacement)
        else {
            return
        }
        method_exchangeImplementations(originalMethod, swizzledMethod)
    }
}

private extension URLSessionConfiguration {
    @objc class var aidoku_default: URLSessionConfiguration {
        let config = self.aidoku_default
        injectDomainRecorder(into: config)
        return config
    }

    @objc class var aidoku_ephemeral: URLSessionConfiguration {
        let config = self.aidoku_ephemeral
        injectDomainRecorder(into: config)
        return config
    }

    static func injectDomainRecorder(into config: URLSessionConfiguration) {
        var classes = config.protocolClasses ?? []
        if !classes.contains(where: { $0 == DomainRecorderURLProtocol.self }) {
            classes.insert(DomainRecorderURLProtocol.self, at: 0)
            config.protocolClasses = classes
        }
    }
}
