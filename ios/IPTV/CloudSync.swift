import Foundation
import CryptoKit

// Favorites, recent channels and watch positions, shared between the person's devices through iCloud's key-value store.
// The login, the playlist address and stream addresses never go there, nor anything they could be rebuilt from:
// only ids (or irreversible hashes), dates, positions and programme titles.

/// The three things that sync, each one compact JSON value per login.
enum SyncKind: String, CaseIterable {
    case favorites = "fav", recents = "rec", resume = "res"

    var cap: Int {
        switch self {
        case .favorites: return 300
        case .recents: return 50
        case .resume: return 200
        }
    }
}

/// One favorite, recent channel or watch position. The short names keep the iCloud value small.
struct SyncEntry: Codable, Equatable {
    var at: Double                   // seconds since 1970 of the last change
    var removed: Bool? = nil         // a removal mark, so that what was taken out does not come back
    var position: Double? = nil
    var length: Double? = nil
    var series: String? = nil
    var title: String? = nil
    var season: Int? = nil
    var episode: Int? = nil

    var isRemoved: Bool { removed == true }

    enum CodingKeys: String, CodingKey {
        case at = "t", removed = "x", position = "p", length = "l", series = "s", title = "n", season = "a", episode = "e"
    }
}

typealias SyncList = [String: SyncEntry]

/// Pure: what two copies of a list become.
enum SyncMerge {
    static let tombstoneLife: Double = 60 * 86_400

    /// The newer change wins; at the same instant a removal wins, then the further position.
    static func newer(_ a: SyncEntry, _ b: SyncEntry) -> SyncEntry {
        if a.at != b.at { return a.at > b.at ? a : b }
        if a.isRemoved != b.isRemoved { return a.isRemoved ? a : b }
        return (a.position ?? 0) >= (b.position ?? 0) ? a : b
    }

    /// Per entry the newest wins. Old removal marks are dropped; the newest `cap` entries (and as many marks) are kept.
    static func merge(_ a: SyncList, _ b: SyncList, cap: Int, now: Date) -> SyncList {
        var all = a
        for (key, entry) in b {
            if let mine = all[key] { all[key] = newer(mine, entry) } else { all[key] = entry }
        }
        let oldest = now.timeIntervalSince1970 - tombstoneLife
        let sorted = all.filter { !$0.value.isRemoved || $0.value.at >= oldest }
            .sorted { $0.value.at != $1.value.at ? $0.value.at > $1.value.at : $0.key < $1.key }
        var out = SyncList()
        var live = 0, marks = 0
        for (key, entry) in sorted {
            if entry.isRemoved {
                guard marks < cap else { continue }
                marks += 1
            } else {
                guard live < cap else { continue }
                live += 1
            }
            out[key] = entry
        }
        return out
    }

    static func encode(_ list: SyncList) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys   // the same list gives the same bytes: nothing is written twice
        return try? encoder.encode(list)
    }

    /// What does not look like an id or neutral text is ignored: the value comes from outside this device.
    static func decode(_ data: Data, kind: SyncKind) -> SyncList {
        guard let list = try? JSONDecoder().decode(SyncList.self, from: data) else { return [:] }
        return list.filter { SyncKeys.isValid($0.key, kind) && $0.value.at.isFinite }
    }
}

/// What names things in iCloud. Nothing here can be turned back into a login or an address.
enum SyncKeys {
    static func shortHash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The provider's host, the account and the password ("" when there is none).
    static func login(of source: Source) -> (host: String, user: String, password: String) {
        switch source {
        case .xtream(let host, let account, let password):
            return ((URL(string: host)?.host ?? host).lowercased(), account, password)
        case .m3u(let address):
            let parts = URLComponents(string: address)
            let items = parts?.queryItems ?? []
            let user = items.first(where: { $0.name == "username" })?.value ?? parts?.user ?? ""
            let password = items.first(where: { $0.name == "password" })?.value ?? parts?.password ?? ""
            return ((parts?.host ?? "").lowercased(), user, password)
        }
    }

    /// One per login (host and account), so that two logins never mix.
    static func scope(_ source: Source) -> String {
        let l = login(of: source)
        switch source {
        case .xtream:
            return shortHash("x|" + l.host + "|" + l.user)
        case .m3u(let address):
            // a playlist with no account name is told apart by its own address (only its hash is used)
            return shortHash("m|" + l.host + "|" + (l.user.isEmpty ? address : l.user))
        }
    }

    /// A channel's name in iCloud: the Xtream stream id, or the hash of a playlist address without its account and password.
    static func channel(_ ref: String, _ source: Source) -> String {
        if case .xtream = source, Feed.digits(ref) != nil { return ref }
        let l = login(of: source)
        let secrets = Set([l.user, l.password, Feed.esc(l.user), Feed.esc(l.password)].filter { !$0.isEmpty })
        let parts = ref.split(omittingEmptySubsequences: false, whereSeparator: { "/?&=".contains($0) })
        return "h" + shortHash(parts.map { secrets.contains(String($0)) ? "*" : String($0) }.joined(separator: "/"))
    }

    static func isValid(_ key: String, _ kind: SyncKind) -> Bool {
        if kind == .resume {
            guard key.hasPrefix("m:") || key.hasPrefix("e:") else { return false }
            return Feed.digits(String(key.dropFirst(2))) != nil
        }
        if Feed.digits(key) != nil { return true }
        return key.count == 17 && key.hasPrefix("h") && key.dropFirst().allSatisfy(\.isHexDigit)
    }

    /// A title that may go to iCloud: nil when it holds something like an address or the login.
    static func safeTitle(_ title: String?, _ source: Source) -> String? {
        guard let title, !title.isEmpty else { return nil }
        let low = title.lowercased()
        if low.contains("http") || low.contains("://") { return nil }
        let l = login(of: source)
        if [l.host, l.user, l.password].contains(where: { $0.count >= 3 && low.contains($0.lowercased()) }) { return nil }
        return String(title.prefix(120))
    }
}

/// The part of iCloud's key-value store that is used; the tests give their own.
protocol CloudStore: AnyObject {
    func read(_ key: String) -> Data?
    func write(_ data: Data, _ key: String)
    func refresh()
}

/// With no iCloud account or no entitlement this store keeps nothing and says nothing: the app works as before.
extension NSUbiquitousKeyValueStore: CloudStore {
    func read(_ key: String) -> Data? { data(forKey: key) }
    func write(_ data: Data, _ key: String) { set(data, forKey: key) }
    func refresh() { _ = synchronize() }
}

/// Keeps this device's dated copy of the three lists and exchanges it with the store.
@MainActor
final class CloudSync {
    nonisolated static let settingKey = "iptv.icloud.sync"
    nonisolated static var enabled: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }

    private struct Journal: Codable {
        var scope = ""
        var lists: [String: SyncList] = [:]
    }

    private let store: CloudStore?
    private let file: URL
    private var journal = Journal()
    private var pending: Task<Void, Never>?
    private var exchangedAt = Date.distantPast
    /// Time to exchange: something changed here or in iCloud.
    var due: (() -> Void)?

    var available: Bool { store != nil }

    init(store: CloudStore?, file: URL) {
        self.store = store
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Journal.self, from: data) { journal = saved }
        if let cloud = store as? NSUbiquitousKeyValueStore {
            NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                   object: cloud, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedule() }
            }
        }
        store?.refresh()
    }

    /// The app is in front again: asks iCloud for news.
    func refresh() {
        store?.refresh()
        schedule()
    }

    /// A change made on this device, dated.
    func note(_ kind: SyncKind, key: String, entry: SyncEntry, scope: String) {
        guard SyncKeys.isValid(key, kind) else { return }
        use(scope)
        journal.lists[kind.rawValue, default: [:]][key] = entry
        save()
        schedule()
    }

    /// Writes are a few seconds apart at least, however many changes there are.
    func schedule() {
        guard store != nil, pending == nil else { return }
        let wait: Double = max(2, 5 - Date().timeIntervalSince(exchangedAt))
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.due?()
        }
    }

    /// Merges iCloud's lists with this device's and writes back what differs. `seed` is what the device holds:
    /// entries the journal does not know yet (from before sync) are added, with their old dates.
    /// Returns the merged lists for the kinds iCloud had something for.
    func exchange(scope: String, seed: [SyncKind: SyncList], now: Date = Date()) -> [SyncKind: SyncList] {
        guard let store else { return [:] }
        pending?.cancel()
        pending = nil
        exchangedAt = now
        use(scope)
        var out: [SyncKind: SyncList] = [:]
        for kind in SyncKind.allCases {
            var mine = journal.lists[kind.rawValue] ?? [:]
            for (key, entry) in seed[kind] ?? [:] where mine[key] == nil && SyncKeys.isValid(key, kind) { mine[key] = entry }
            let name = kind.rawValue + "." + scope
            let old = store.read(name)
            let theirs = old.map { SyncMerge.decode($0, kind: kind) } ?? [:]
            let merged = SyncMerge.merge(mine, theirs, cap: kind.cap, now: now)
            journal.lists[kind.rawValue] = merged
            if let data = SyncMerge.encode(merged), data != old, !(merged.isEmpty && old == nil) { store.write(data, name) }
            if old != nil { out[kind] = merged }
        }
        save()
        return out
    }

    /// Logging out, or another login: this device's copy goes; what is in iCloud stays for that login.
    func forget() {
        pending?.cancel()
        pending = nil
        journal = Journal()
        try? FileManager.default.removeItem(at: file)
    }

    private func use(_ scope: String) {
        if journal.scope != scope { journal = Journal(scope: scope) }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(journal) else { return }
        Disk.write(data, to: file)
    }
}
