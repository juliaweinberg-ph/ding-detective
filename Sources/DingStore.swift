import AppKit
import Combine

struct Ding: Codable, Identifiable, Equatable {
    var id = UUID()
    var date: Date
    var bundleID: String?
    var appName: String
    var appPath: String?
    /// A sound was actually detected (vs. a notification that arrived silently).
    var heard: Bool
    /// Sound came from the system sound server (notification banner / alert), not the app itself.
    var viaSystem = false
    var duration: Double = 0
    /// Silent mode muted it as it played.
    var silenced: Bool?
    var title: String?
    var subtitle: String?
    var body: String?
    var site: String?
    var notificationRec: Int64?
    /// Opens the exact message or conversation, when the notification said which one.
    var link: URL?
    var thread: String?
    var isDirectMessage: Bool?
    var triage: Triage?
    var triageReason: String?
    var triageSource: TriageSource?
    /// Handled: no longer listed under Needs you.
    var done: Bool?

    var isIdentified: Bool { bundleID != nil }

    var summary: String? {
        let parts = [title, body].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " — ")
    }

    mutating func attach(_ origin: NotificationOrigin?) {
        site = origin?.site
        link = origin?.link
        thread = origin?.thread
        isDirectMessage = origin?.isDirectMessage
    }
}

extension Ding {
    var triageInput: TriageInput {
        // Slack writes mentions as @your-name; the sorter knows you as @you.
        var text = body ?? ""
        let name = NSFullUserName()
        for mention in [name, name.split(separator: " ").first.map(String.init) ?? "", NSUserName()] where !mention.isEmpty {
            text = text.replacingOccurrences(of: "@" + mention, with: "@you", options: .caseInsensitive)
        }
        return TriageInput(app: site == "mail.superhuman.com" ? "Superhuman" : appName, title: title ?? "",
                           subtitle: subtitle ?? "", body: text, isDirectMessage: isDirectMessage ?? false)
    }
}

/// One conversation that needs you.
struct NeedsItem: Identifiable {
    var id: String { key }
    let key: String
    let ding: Ding
    let ids: [UUID]
}

struct IncomingNotification {
    let rec: Int64
    let bundleID: String
    let date: Date
    let title: String?
    let subtitle: String?
    let body: String?
    var origin: NotificationOrigin?
}

struct AppStat: Identifiable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
    let path: String?
    var today = 0
    var total = 0
    var heard = 0
    var last: Date = .distantPast
    var hourly = [Int](repeating: 0, count: 24)
}

@MainActor
final class DingStore: ObservableObject {
    @Published private(set) var dings: [Ding] = []
    @Published var ignored: Set<String> {
        didSet { UserDefaults.standard.set(Array(ignored), forKey: "ignored") }
    }
    @Published var soundsOnly: Bool {
        didSet { UserDefaults.standard.set(soundsOnly, forKey: "soundsOnly") }
    }
    @Published var appFilter: String?
    @Published var tab: WidgetTab = .needs
    /// One-line asks by conversation, each tied to the exact notifications it was written from.
    @Published private var asks: [String: (ids: [UUID], text: String?)] = [:]
    /// Silent mode: dings are muted as they play but still logged.
    @Published var silent: Bool {
        didSet { UserDefaults.standard.set(silent, forKey: "silent") }
    }
    /// Widget shrunk to a one-line bar showing just the latest ding.
    @Published var collapsed: Bool {
        didSet { UserDefaults.standard.set(collapsed, forKey: "collapsed") }
    }
    @Published var preciseAudio = false
    @Published var notificationAccess = false
    /// Bumped whenever a ding is heard, so the UI can flash.
    @Published private(set) var lastHeardID: UUID?

    var onHeard: ((Ding) -> Void)?
    /// Something was logged or re-sorted, so there may be triage work to do.
    var onNeedsWork: (() -> Void)?

    static let defaultIgnored: Set<String> = [
        "com.apple.Music", "com.spotify.client", "com.apple.QuickTimePlayerX", "com.apple.TV",
        "com.apple.podcasts", "us.zoom.xos", "com.apple.FaceTime", "com.microsoft.teams2",
        "com.cheapassjimmy.dingdetective",
    ]

    private let correlationWindow: TimeInterval = 4
    private let fileURL: URL
    private var saveWork: DispatchWorkItem?

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ding Detective", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("dings.json")
        ignored = Set(UserDefaults.standard.stringArray(forKey: "ignored") ?? Array(Self.defaultIgnored))
        soundsOnly = UserDefaults.standard.object(forKey: "soundsOnly") as? Bool ?? false
        collapsed = UserDefaults.standard.bool(forKey: "collapsed")
        silent = UserDefaults.standard.bool(forKey: "silent")
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([Ding].self, from: data) {
            dings = saved
        }
    }

    // MARK: Queries

    var visibleDings: [Ding] {
        dings.filter { ding in
            if let id = ding.bundleID, ignored.contains(id) { return false }
            if soundsOnly && !ding.heard { return false }
            if let appFilter, ding.bundleID != appFilter { return false }
            return true
        }
    }

    var latestHeard: Ding? {
        dings.first { $0.heard && !ignored.contains($0.bundleID ?? "") }
    }

    var stats: [AppStat] {
        var byApp: [String: AppStat] = [:]
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: Date())
        let dayAgo = Date().addingTimeInterval(-86_400)
        for ding in dings {
            guard let id = ding.bundleID, !ignored.contains(id) else { continue }
            var stat = byApp[id] ?? AppStat(bundleID: id, name: ding.appName, path: ding.appPath)
            stat.total += 1
            if ding.heard { stat.heard += 1 }
            if ding.date >= startOfDay { stat.today += 1 }
            if ding.date > stat.last { stat.last = ding.date }
            if ding.date > dayAgo {
                // Clamp: a future-dated ding (scheduled notification, clock change) would index past the end.
                let hoursAgo = max(0, min(23, Int(Date().timeIntervalSince(ding.date) / 3600)))
                stat.hourly[23 - hoursAgo] += 1
            }
            byApp[id] = stat
        }
        return byApp.values.sorted { ($0.today, $0.total, $0.last) > ($1.today, $1.total, $1.last) }
    }

    // MARK: Mutations

    /// A sound was detected. `app` is nil for system-played sounds (notification banners),
    /// which get attributed once the matching notification shows up.
    @discardableResult
    func recordSound(app: AppInfo?, viaSystem: Bool, silenced: Bool = false, at date: Date = Date()) -> UUID? {
        if let id = app?.bundleID, ignored.contains(id) { return nil }
        if app == nil, dings.contains(where: { $0.heard && $0.bundleID != nil && !$0.viaSystem
                                               && abs($0.date.timeIntervalSince(date)) < 1.5 }) {
            return nil
        }

        // A notification may already have been logged for this sound.
        if let index = dings.firstIndex(where: { candidate in
            !candidate.heard && candidate.notificationRec != nil
                && abs(candidate.date.timeIntervalSince(date)) < correlationWindow
                && (app == nil || Self.sameApp(candidate.bundleID, app?.bundleID))
        }) {
            dings[index].heard = true
            dings[index].viaSystem = viaSystem
            dings[index].silenced = silenced
            announce(dings[index])
            return dings[index].id
        }

        let ding = Ding(date: date, bundleID: app?.bundleID, appName: app?.name ?? "System sound",
                        appPath: app?.path, heard: true, viaSystem: viaSystem, silenced: silenced)
        insert(ding)
        announce(ding)
        return ding.id
    }

    func recordNotification(_ note: IncomingNotification, announceIfMatched: Bool = true) {
        if let known = dings.firstIndex(where: { $0.notificationRec == note.rec }) {
            // Logged by an older version that didn't capture links.
            if dings[known].link == nil, note.origin?.link != nil {
                dings[known].attach(note.origin)
                scheduleSave()
            }
            return
        }
        let app = AppResolver.shared.app(forBundleID: note.bundleID)

        if ignored.contains(app.bundleID) {
            // The banner's sound was logged as an unattributed system sound a moment ago;
            // now that we know it was an ignored app's, drop it.
            dings.removeAll { candidate in
                candidate.bundleID == nil && candidate.viaSystem && candidate.notificationRec == nil
                    && abs(candidate.date.timeIntervalSince(note.date)) < correlationWindow
            }
            scheduleSave()
            return
        }

        // Attach to a sound heard around the same time, from this app or from the system.
        if let index = dings.firstIndex(where: { candidate in
            candidate.heard && candidate.notificationRec == nil
                && abs(candidate.date.timeIntervalSince(note.date)) < correlationWindow
                && (candidate.bundleID == nil || Self.sameApp(candidate.bundleID, app.bundleID))
        }) {
            dings[index].bundleID = app.bundleID
            dings[index].appName = app.name
            dings[index].appPath = app.path
            dings[index].title = note.title
            dings[index].subtitle = note.subtitle
            dings[index].body = note.body
            dings[index].attach(note.origin)
            dings[index].notificationRec = note.rec
            if announceIfMatched { announce(dings[index]) }
            scheduleSave()
            onNeedsWork?()
            return
        }

        var ding = Ding(date: note.date, bundleID: app.bundleID, appName: app.name, appPath: app.path,
                        heard: false, title: note.title, subtitle: note.subtitle, body: note.body,
                        notificationRec: note.rec)
        ding.attach(note.origin)
        insert(ding)
        onNeedsWork?()
    }

    func updateDuration(_ id: UUID, _ duration: Double) {
        guard let index = dings.firstIndex(where: { $0.id == id }) else { return }
        dings[index].duration = duration
        scheduleSave()
    }

    /// A sound turned out to be music / video / a call rather than a ding.
    func discardSound(_ id: UUID) {
        guard let index = dings.firstIndex(where: { $0.id == id }) else { return }
        if dings[index].notificationRec != nil {
            dings[index].heard = false
            scheduleSave()
        } else {
            remove(id)
        }
    }

    func remove(_ id: UUID) {
        dings.removeAll { $0.id == id }
        scheduleSave()
    }

    func ignore(_ bundleID: String?) {
        guard let bundleID else { return }
        ignored.insert(bundleID)
        if appFilter == bundleID { appFilter = nil }
    }

    func clear() {
        dings.removeAll()
        scheduleSave()
    }

    // MARK: Triage

    /// How far back Needs you looks.
    private let triageWindow: TimeInterval = 24 * 3600

    private func isTriageable(_ ding: Ding) -> Bool {
        ding.notificationRec != nil && ding.summary != nil && !ignored.contains(ding.bundleID ?? "")
            && Date().timeIntervalSince(ding.date) < triageWindow
    }

    var nextUntriaged: Ding? { dings.first { $0.triage == nil && isTriageable($0) } }

    func setTriage(_ id: UUID, _ result: TriageResult) {
        guard let index = dings.firstIndex(where: { $0.id == id }), dings[index].triageSource != .you else { return }
        dings[index].triage = result.label
        dings[index].triageReason = result.reason
        dings[index].triageSource = result.source
        scheduleSave()
    }

    /// Your own call on a ding. Also used as an example for sorting similar ones.
    func correct(_ ids: [UUID], to label: Triage) {
        for index in dings.indices where ids.contains(dings[index].id) {
            dings[index].triage = label
            dings[index].triageReason = nil
            dings[index].triageSource = .you
            dings[index].done = nil
        }
        scheduleSave()
        onNeedsWork?()
    }

    /// nil once the conversation changes, so an ask never outlives what it was about.
    func ask(for item: NeedsItem) -> String? {
        guard let ask = asks[item.key], ask.ids == item.ids else { return nil }
        return ask.text
    }

    var nextWithoutAsk: NeedsItem? { needs.first { asks[$0.key]?.ids != $0.ids } }

    func setAsk(_ item: NeedsItem, _ text: String?) {
        asks[item.key] = (item.ids, text)
        let open = Set(needs.map(\.key))
        asks = asks.filter { open.contains($0.key) }
    }

    /// The conversation's recent messages as one, oldest first.
    func conversation(_ item: NeedsItem) -> TriageInput {
        let recent = dings.filter { item.ids.contains($0.id) }.prefix(4).reversed().map(\.triageInput)
        let main = item.ding.triageInput
        return TriageInput(app: main.app, title: main.title, subtitle: main.subtitle,
                           body: recent.map(\.body).joined(separator: " / "), isDirectMessage: main.isDirectMessage)
    }

    func markDone(_ ids: [UUID]) {
        for index in dings.indices where ids.contains(dings[index].id) { dings[index].done = true }
        scheduleSave()
    }

    /// Most recent corrections, with the ones from the same app first.
    func corrections(for ding: Ding) -> [(TriageInput, Triage)] {
        let yours = dings.filter { $0.triageSource == .you && $0.triage != nil }
        let sorted = yours.filter { $0.bundleID == ding.bundleID } + yours.filter { $0.bundleID != ding.bundleID }
        return sorted.prefix(6).map { ($0.triageInput, $0.triage!) }
    }

    /// Open items that need you, one per conversation, most pressing first.
    var needs: [NeedsItem] {
        var order: [String] = []
        var groups: [String: [Ding]] = [:]
        for ding in dings where ding.done != true && (ding.triage == .now || ding.triage == .later) && isTriageable(ding) {
            let key = "\(ding.bundleID ?? "")|\(ding.thread ?? ding.title ?? ding.id.uuidString)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(ding)
        }
        let items = order.map { key -> NeedsItem in
            let group = groups[key]!
            return NeedsItem(key: key, ding: group.first { $0.triage == .now } ?? group[0], ids: group.map(\.id))
        }
        return items.filter { $0.ding.triage == .now } + items.filter { $0.ding.triage != .now }
    }

    // MARK: Links

    static let browsers = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac",
                           "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
                           "com.apple.Safari", "org.mozilla.firefox"]

    func canOpenSite(_ ding: Ding) -> Bool {
        ding.site != nil && Self.browsers.contains(where: { ding.bundleID?.hasPrefix($0) == true })
    }

    /// Jump to wherever the ding came from: the website (in the browser that sent it) or the app.
    func open(_ ding: Ding) {
        let workspace = NSWorkspace.shared
        let appURL = ding.appPath.map { URL(fileURLWithPath: $0) }
            ?? ding.bundleID.flatMap { workspace.urlForApplication(withBundleIdentifier: $0) }

        if let link = ding.link, let appURL {
            workspace.open([link], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        if canOpenSite(ding), let site = ding.site, let url = URL(string: "https://\(site)") {
            if let appURL {
                workspace.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
            } else {
                workspace.open(url)
            }
            return
        }
        if let appURL {
            workspace.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: Private

    private func insert(_ ding: Ding) {
        let index = dings.firstIndex { $0.date < ding.date } ?? dings.endIndex
        dings.insert(ding, at: index)
        if dings.count > 2000 { dings.removeLast(dings.count - 2000) }
        scheduleSave()
    }

    private func announce(_ ding: Ding) {
        debugLog("DING \(ding.appName) system=\(ding.viaSystem) silenced=\(ding.silenced == true) text=\(ding.summary != nil) link=\(ding.link != nil)")
        lastHeardID = ding.id
        onHeard?(ding)
        scheduleSave()
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let snapshot = dings
        let url = fileURL
        let work = DispatchWorkItem {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
        saveWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1, execute: work)
    }

    private static func sameApp(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a == b || a.hasPrefix(b + ".") || b.hasPrefix(a + ".")
    }
}
