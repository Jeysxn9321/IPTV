import Foundation
import Security
import Observation

/// The login lives here and nowhere else: never in a log, a URL shown to the user, the cache file or git.
enum Keychain {
    private static let service = "iptv.source"

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    static func save(_ source: Source) {
        guard let data = try? JSONEncoder().encode(source) else { return }
        SecItemDelete(query() as CFDictionary)
        var add = query()
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly   // never syncs to iCloud
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load() -> Source? {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Source.self, from: data)
    }

    static func clear() { SecItemDelete(query() as CFDictionary) }
}

enum FeedError: Error { case bad, tooBig, empty }

/// Files written by the app: encrypted at rest and left out of backups.
enum Disk {
    static func write(_ data: Data, to url: URL) {
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        var u = url
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
    }
}

/// Where a film or an episode was left: key "m:<id>" or "e:<id>".
/// `seriesID`, `title`, `season` and `episode` are newer than the first files: they decode to nil when missing.
/// An episode keeps its series (id and name) and its place, so the "Continue" row can find it again.
struct Resume: Codable {
    var position: Double
    var length: Double
    var at: Date
    var seriesID: String? = nil
    var title: String? = nil
    var season: Int? = nil
    var episode: Int? = nil

    private enum CodingKeys: String, CodingKey { case position, length, at, seriesID, title, season, episode }

    init(position: Double, length: Double, at: Date, seriesID: String? = nil, title: String? = nil,
         season: Int? = nil, episode: Int? = nil) {
        self.position = position; self.length = length; self.at = at
        self.seriesID = seriesID; self.title = title; self.season = season; self.episode = episode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try c.decode(Double.self, forKey: .position)
        length = try c.decode(Double.self, forKey: .length)
        at = try c.decode(Date.self, forKey: .at)
        seriesID = try c.decodeIfPresent(String.self, forKey: .seriesID)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        season = try c.decodeIfPresent(Int.self, forKey: .season)
        episode = try c.decodeIfPresent(Int.self, forKey: .episode)
    }
}

/// One item of the "Continue" row: the film, or the series of an episode left part way.
struct ContinueEntry: Identifiable {
    let key: String          // "m:<id>" or "e:<id>"
    let item: VodItem        // the film, or the series (its poster)
    let resume: Resume
    var id: String { key }
    var season: Int? { resume.season }
    var episode: Int? { resume.episode }
    var isEpisode: Bool { key.hasPrefix("e:") }
    var progress: Double {
        guard resume.length > 0 else { return 0 }
        return min(1, max(0, resume.position / resume.length))
    }
}

/// A row of films or series (a provider category). An empty name is shown without a title.
struct VodGroup: Identifiable {
    let name: String
    let items: [VodItem]
    var id: String { name }
}

private struct SavedVod: Codable {
    var items: [VodItem]
    var fetchedAt: Date
}

@MainActor @Observable
final class Library {
    private(set) var channels: [Channel] = []
    private(set) var groups: [(name: String, channels: [Channel])] = []
    private(set) var favorites: Set<String> = []
    private(set) var recents: [String] = []
    private(set) var source: Source?
    private(set) var loading = false
    private(set) var failed = false

    private(set) var movies: [VodItem] = []
    private(set) var series: [VodItem] = []
    private(set) var movieRows: [VodGroup] = []
    private(set) var seriesRows: [VodGroup] = []
    private(set) var vodLoading: Set<VodKind> = []
    private(set) var resume: [String: Resume] = [:]

    // What the screens show: the picks of the three filter menus and what passes them (see Filters.swift).
    var filterCountry = ""
    var filterLanguage = ""
    var filterCategory = ""
    var countries: [String] = []
    var languages: [String] = []
    var categoryNames: [String] = []
    var visibleChannels: [Channel] = []
    var visibleGroups: [(name: String, channels: [Channel])] = []
    /// Bumped when a guide has been fetched, so the screens that show programmes redraw.
    var guideRev = 0
    @ObservationIgnored private(set) var numbers: [String: Int] = [:]   // channel ref -> its place in its group (1...)

    let guideStore = GuideStore()
    let logos: LogoCatalog

    private var byRef: [String: Channel] = [:]
    @ObservationIgnored private var vodFetched: [VodKind: Date] = [:]
    @ObservationIgnored private var vodWanted: Set<VodKind> = []
    @ObservationIgnored private var episodeCache: [String: [(season: Int, episodes: [Episode])]] = [:]
    @ObservationIgnored private var episodeOrder: [String] = []
    private let fileURL: URL
    private let session: URLSession

    init(directory: URL? = nil, session: URLSession? = nil, source: Source? = nil) {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("library.json")
        logos = LogoCatalog(directory: dir)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        self.session = session ?? URLSession(configuration: config)
        self.source = source ?? Keychain.load()
        filterCountry = UserDefaults.standard.string(forKey: Library.filterKey(.country)) ?? ""
        filterLanguage = UserDefaults.standard.string(forKey: Library.filterKey(.language)) ?? ""
        filterCategory = UserDefaults.standard.string(forKey: Library.filterKey(.category)) ?? ""
        load()
    }

    // MARK: Playing

    func url(for c: Channel) -> URL? {
        switch source {
        case .xtream(let host, let account, let password)?:
            return Feed.liveURL(host: host, account: account, password: password, id: c.ref)
        case .m3u?:
            return Feed.isWeb(c.ref) ? URL(string: c.ref) : nil
        case nil:
            return nil
        }
    }

    /// The address AirPlay can play: a live Xtream channel as HLS (`.m3u8`); a playlist address as it is. Never logged.
    func airplayURL(for c: Channel) -> URL? {
        guard isXtream, let u = url(for: c) else { return nil }
        return Feed.airplayURL(u)
    }

    func url(forMovie m: VodItem) -> URL? {
        guard case .xtream(let host, let account, let password)? = source,
              let u = Feed.movieURL(host: host, account: account, password: password, id: m.id, ext: m.ext),
              Feed.isWeb(u.absoluteString) else { return nil }
        return u
    }

    func url(forEpisode e: Episode) -> URL? {
        guard case .xtream(let host, let account, let password)? = source,
              let u = Feed.episodeURL(host: host, account: account, password: password, id: e.id, ext: e.ext),
              Feed.isWeb(u.absoluteString) else { return nil }
        return u
    }

    var isXtream: Bool {
        if case .xtream? = source { return true }
        return false
    }

    func channel(_ ref: String) -> Channel? { byRef[ref] }

    /// A channel's number: its place in its group, whatever the filters show (the PC page's number).
    func number(of c: Channel, fallback: Int) -> Int { numbers[c.ref] ?? fallback }
    func isFavorite(_ c: Channel) -> Bool { favorites.contains(c.ref) }
    var favoriteChannels: [Channel] { channels.filter { favorites.contains($0.ref) } }
    var recentChannels: [Channel] { recents.compactMap { byRef[$0] } }

    func toggleFavorite(_ c: Channel) {
        if favorites.contains(c.ref) { favorites.remove(c.ref) } else { favorites.insert(c.ref) }
        save()
    }

    func watched(_ c: Channel) {
        recents.removeAll { $0 == c.ref }
        recents.insert(c.ref, at: 0)
        if recents.count > 10 { recents.removeLast(recents.count - 10) }
        save()
    }

    // MARK: Where a film or an episode was left

    private func isResumable(_ r: Resume) -> Bool {
        r.position >= 10 && (r.length <= 0 || r.position < r.length - 90)
    }

    /// The fraction watched, only for a film or episode left part way (not at the very start, not in the last 90 s).
    func progress(_ key: String) -> Double? {
        guard let r = resume[key], r.length > 0, isResumable(r) else { return nil }
        return min(1, max(0, r.position / r.length))
    }

    /// Seconds to start at: the saved position under the same rule, else 0.
    func startPosition(_ key: String) -> Double {
        guard let r = resume[key], isResumable(r) else { return 0 }
        return r.position
    }

    /// The films or the episodes left part way, newest first (at most 20). A film or series the list no longer has is left out.
    func continueList(_ kind: VodKind) -> [ContinueEntry] {
        let prefix = kind == .movies ? "m:" : "e:"
        var candidates: [(key: String, resume: Resume, id: String)] = []
        for (key, r) in resume where key.hasPrefix(prefix) && isResumable(r) {
            if kind == .movies {
                candidates.append((key, r, String(key.dropFirst(2))))
            } else if let sid = r.seriesID {
                candidates.append((key, r, sid))
            }
        }
        guard !candidates.isEmpty else { return [] }
        candidates.sort { $0.resume.at > $1.resume.at }
        var wanted = Set<String>()
        for c in candidates { wanted.insert(c.id) }
        var found: [String: VodItem] = [:]
        let list: [VodItem] = vodItems(kind)
        for v in list where wanted.contains(v.id) { found[v.id] = v }
        var out: [ContinueEntry] = []
        for c in candidates {
            guard let item = found[c.id] else { continue }
            out.append(ContinueEntry(key: c.key, item: item, resume: c.resume))
            if out.count >= 20 { break }
        }
        return out
    }

    func record(key: String, position: Double, length: Double, ended: Bool,
                seriesID: String? = nil, title: String? = nil, season: Int? = nil, episode: Int? = nil,
                at date: Date = Date()) {
        guard position.isFinite, length.isFinite else { return }
        let r = Resume(position: max(0, position), length: max(0, length), at: date,
                       seriesID: seriesID, title: title, season: season, episode: episode)
        if ended || !isResumable(r) {
            guard resume.removeValue(forKey: key) != nil else { return }
        } else {
            resume[key] = r
            if resume.count > 300 {
                let newest = resume.sorted { $0.value.at > $1.value.at }.prefix(300)
                resume = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
            }
        }
        save()
    }

    // MARK: Logging in

    /// An empty account and password means the first field is an M3U playlist address.
    @discardableResult
    func logIn(address: String, account: String, password: String) async -> Bool {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let new: Source
        if u.isEmpty && password.isEmpty {
            guard Feed.isWeb(a) else { failed = true; return false }
            new = .m3u(url: a)
        } else {
            guard let host = Feed.baseHost(a) else { failed = true; return false }
            new = .xtream(host: host, account: u, password: password)
        }
        return await load(from: new)
    }

    func reload() async {
        guard let s = source else { return }
        _ = await load(from: s)
        for kind in [VodKind.movies, .series] where vodWanted.contains(kind) || !vodItems(kind).isEmpty {
            await loadVod(kind, force: true)
        }
        await logos.start()   // renews the logo list when it is more than 30 days old
    }

    func logOut() {
        Keychain.clear()
        try? FileManager.default.removeItem(at: fileURL)
        clearVod()
        source = nil; favorites = []; recents = []; resume = [:]
        guideStore.reset()
        set([])
    }

    // MARK: Films and series

    private func vodItems(_ kind: VodKind) -> [VodItem] { kind == .movies ? movies : series }

    private func vodFile(_ kind: VodKind) -> URL {
        fileURL.deletingLastPathComponent().appendingPathComponent(kind == .movies ? "movies.json" : "series.json")
    }

    private func clearVod() {
        for kind in [VodKind.movies, .series] { try? FileManager.default.removeItem(at: vodFile(kind)) }
        movies = []; series = []; movieRows = []; seriesRows = []
        vodFetched = [:]; vodWanted = []
        episodeCache = [:]; episodeOrder = []
    }

    private static func rows(_ items: [VodItem]) -> [VodGroup] {
        var order: [String] = []
        var by: [String: [VodItem]] = [:]
        for i in items {
            if by[i.group] == nil { order.append(i.group) }
            by[i.group, default: []].append(i)
        }
        var out = order.filter { !$0.isEmpty }.map { VodGroup(name: $0, items: by[$0] ?? []) }
        if let rest = by[""], !rest.isEmpty { out.append(VodGroup(name: "", items: rest)) }
        return out
    }

    private func setVod(_ kind: VodKind, _ items: [VodItem]) {
        let rows = Library.rows(items)
        if kind == .movies { movies = items; movieRows = rows } else { series = items; seriesRows = rows }
    }

    private func loadVodCache(_ kind: VodKind) {
        guard let data = try? Data(contentsOf: vodFile(kind)),
              let saved = try? JSONDecoder().decode(SavedVod.self, from: data) else { return }
        setVod(kind, saved.items.filter { Feed.digits($0.id) != nil })
        vodFetched[kind] = saved.fetchedAt
    }

    private func saveVod(_ kind: VodKind, fetchedAt: Date) {
        let saved = SavedVod(items: vodItems(kind), fetchedAt: fetchedAt)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        write(data, to: vodFile(kind))
    }

    /// Xtream only. Shows the cached list at once; fetches again when it is older than 6 hours or when forced.
    func loadVod(_ kind: VodKind, force: Bool = false) async {
        guard case .xtream(let host, let account, let password)? = source else { return }
        vodWanted.insert(kind)
        guard !vodLoading.contains(kind) else { return }
        if !force, let at = vodFetched[kind], !vodItems(kind).isEmpty, Date().timeIntervalSince(at) < 6 * 3600 { return }
        let streamsAction = kind == .movies ? "get_vod_streams" : "get_series"
        let categoriesAction = kind == .movies ? "get_vod_categories" : "get_series_categories"
        guard let streamsURL = Feed.apiURL(host: host, account: account, password: password, action: streamsAction),
              let categoriesURL = Feed.apiURL(host: host, account: account, password: password, action: categoriesAction)
        else { return }
        let asked = source
        vodLoading.insert(kind)
        defer { vodLoading.remove(kind) }
        do {
            async let streams = get(streamsURL)
            async let categories = try? get(categoriesURL)
            let streamData = try await streams
            let categoryData = await categories
            let list = await Task.detached(priority: .utility) {
                Feed.parseVod(kind: kind, streams: streamData, categories: categoryData)
            }.value
            guard source == asked, !list.isEmpty else { return }   // another login in the meantime, or nothing usable
            let now = Date()
            setVod(kind, list)
            vodFetched[kind] = now
            saveVod(kind, fetchedAt: now)
        } catch {
            // the cached list stays on screen
        }
    }

    /// Seasons and episodes of one series (the last 50 are kept in memory).
    func episodes(of item: VodItem) async -> [(season: Int, episodes: [Episode])] {
        guard case .xtream(let host, let account, let password)? = source, Feed.digits(item.id) != nil else { return [] }
        if let hit = episodeCache[item.id] { return hit }
        guard let url = Feed.apiURL(host: host, account: account, password: password, action: "get_series_info&series_id=\(item.id)")
        else { return [] }
        let asked = source
        guard let data = try? await get(url) else { return [] }
        let list = await Task.detached(priority: .utility) { Feed.parseSeriesInfo(data) }.value
        guard source == asked else { return [] }
        if !list.isEmpty {
            episodeCache[item.id] = list
            episodeOrder.removeAll { $0 == item.id }
            episodeOrder.append(item.id)
            while episodeOrder.count > 50 { episodeCache[episodeOrder.removeFirst()] = nil }
        }
        return list
    }

    private func load(from new: Source) async -> Bool {
        loading = true; failed = false
        defer { loading = false }
        do {
            let list = try await fetch(new)
            guard !list.isEmpty else { throw FeedError.empty }
            let changed = new != source
            source = new
            Keychain.save(new)
            if changed {   // channels, films and episodes are keyed by id: another login has other ones
                favorites = []; recents = []; resume = [:]
                clearVod()
                guideStore.reset()
            }
            set(list)
            recents = recents.filter { byRef[$0] != nil }
            save()
            return true
        } catch {
            failed = true
            return false
        }
    }

    private func fetch(_ s: Source) async throws -> [Channel] {
        switch s {
        case .m3u(let address):
            guard let url = URL(string: address) else { throw FeedError.bad }
            let body = try await get(url)
            return Feed.parseM3U(String(decoding: body, as: UTF8.self))
        case .xtream(let host, let account, let password):
            guard let live = Feed.apiURL(host: host, account: account, password: password, action: "get_live_streams"),
                  let cats = Feed.apiURL(host: host, account: account, password: password, action: "get_live_categories")
            else { throw FeedError.bad }
            async let streams = get(live)
            async let categories = try? get(cats)
            return Feed.parseXtream(streams: try await streams, categories: await categories)
        }
    }

    /// One download with a time cap (the session) and a size cap.
    func get(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw FeedError.bad }
        guard data.count <= 200_000_000 else { throw FeedError.tooBig }
        return data
    }

    // MARK: Index and cache

    /// Used by the tests: the channels without a download.
    func seed(_ list: [Channel]) { set(list); save() }

    /// Used by the tests: films or series without a download.
    func seedVod(_ kind: VodKind, _ items: [VodItem]) { setVod(kind, items) }

    private func set(_ list: [Channel]) {
        let cleaned = LogoSet.clearGeneric(list)   // a provider logo shared by many brands counts as none
        channels = cleaned
        byRef = Dictionary(cleaned.map { ($0.ref, $0) }, uniquingKeysWith: { a, _ in a })
        var order: [String] = []
        var by: [String: [Channel]] = [:]
        var nums: [String: Int] = [:]
        for c in cleaned where c.name.hasPrefix("#####") == false {   // a divider entry is never shown
            if by[c.group] == nil { order.append(c.group) }
            by[c.group, default: []].append(c)
            if nums[c.ref] == nil { nums[c.ref] = by[c.group]?.count ?? 1 }
        }
        numbers = nums
        groups = order.compactMap { g in
            guard let items = by[g], items.count > 1 || order.count == 1 else { return nil }   // a lone channel gets no row
            return (g, items)
        }
        logos.forget()
        refreshFilterValues()
    }

    private struct Saved: Codable {
        var channels: [Channel]
        var favorites: [String]
        var recents: [String]
        var resume: [String: Resume]?     // optional: files written before films existed still decode
    }

    private func load() {
        guard source != nil else { return }
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            favorites = Set(saved.favorites)
            recents = saved.recents
            resume = saved.resume ?? [:]
            set(Geo.fill(saved.channels))   // a file from before countries existed: read them from the group names
        }
        loadVodCache(.movies)
        loadVodCache(.series)
    }

    private func save() {
        let saved = Saved(channels: channels, favorites: Array(favorites), recents: recents, resume: resume)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        write(data, to: fileURL)
    }

    /// Names, ids and picture addresses only; encrypted at rest and left out of backups.
    private func write(_ data: Data, to url: URL) { Disk.write(data, to: url) }
}
