import Foundation

/// One programme of a channel's guide. Times are absolute (the provider sends unix seconds).
struct Programme: Codable, Hashable {
    var start: Date
    var end: Date
    var title: String

    /// The programme on air at `date` and the first one after it.
    static func nowNext(_ list: [Programme], at date: Date = Date()) -> (current: Programme?, next: Programme?) {
        let current = list.first { $0.start <= date && date < $0.end }
        let next = list.first { $0.start > date }
        return (current, next)
    }

    /// 0...1 through the programme.
    func fraction(at date: Date = Date()) -> Double {
        let length = end.timeIntervalSince(start)
        guard length > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(start) / length))
    }

    /// "18:30 – 19:25" in the person's own clock format.
    var range: String {
        let f = Date.FormatStyle(date: .omitted, time: .shortened)
        return "\(start.formatted(f)) – \(end.formatted(f))"
    }
}

extension Feed {
    static let maxProgrammes = 2000

    private static func epgText(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    /// Unix seconds, sent as a string or as a number; nil for anything else.
    private static func epgSeconds(_ v: Any?) -> Int? {
        let t = epgText(v).trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 12, t.allSatisfy(\.isASCII), t.allSatisfy(\.isNumber), let i = Int(t), i > 0 else { return nil }
        return i
    }

    /// Most panels send the title in base64, some in plain text (kept when it is not valid base64 text).
    private static func epgTitle(_ raw: String) -> String {
        let r = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var t = r
        let b64 = r.count >= 4 && r.count % 4 == 0
            && r.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=") })
        if b64, let d = Data(base64Encoded: r), let x = String(data: d, encoding: .utf8),
           !x.unicodeScalars.contains(where: { $0.value <= 8 || ($0.value >= 14 && $0.value <= 31) }) {
            t = x
        }
        return clean(t, max: 120)
    }

    /// A provider's `epg_listings` as programmes, oldest first: rows with no valid times, with an end that is not after
    /// the start, or with no title are dropped. At most 2000.
    static func parseEpg(_ data: Data) -> [Programme] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = root["epg_listings"] as? [Any] else { return [] }
        var out: [Programme] = []
        for case let row as [String: Any] in rows.prefix(20_000) {
            guard let s = epgSeconds(row["start_timestamp"]), let e = epgSeconds(row["stop_timestamp"]), e > s else { continue }
            let title = epgTitle(epgText(row["title"]))
            if title.isEmpty { continue }
            out.append(Programme(start: Date(timeIntervalSince1970: TimeInterval(s)),
                                 end: Date(timeIntervalSince1970: TimeInterval(e)), title: title))
        }
        out.sort { $0.start < $1.start }
        return Array(out.prefix(maxProgrammes))
    }

    /// "2026-11-04 18:00:00" read as UTC, in unix seconds.
    static func utcSeconds(of s: String) -> Int? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let d = f.date(from: s) else { return nil }
        return Int(d.timeIntervalSince1970)
    }

    /// Seconds the provider's clock is ahead of UTC (to the quarter hour), from its login answer; nil when it does not say.
    static func serverOffset(from data: Data) -> Int? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let info = root["server_info"] as? [String: Any],
              let ts = epgSeconds(info["timestamp_now"]),
              let local = utcSeconds(of: epgText(info["time_now"])) else { return nil }
        let off = Int((Double(local - ts) / 900).rounded()) * 900
        return abs(off) > 50_400 ? 0 : off
    }

    /// Replay of a past programme (Xtream timeshift): the provider's own clock (UTC plus `offset` seconds) as
    /// `yyyy-MM-dd:HH-mm`, the length in minutes, and `.ts`. The address carries the login: never logged or shown.
    static func replayURL(host: String, account: String, password: String, id: String, start: Date,
                          minutes: Int, offset: Int = 0) -> URL? {
        guard digits(id) != nil, minutes > 0 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd:HH-mm"
        let at = f.string(from: start.addingTimeInterval(TimeInterval(offset)))
        return URL(string: "\(host)/timeshift/\(esc(account))/\(esc(password))/\(minutes)/\(at)/\(id).ts")
    }
}

/// What the guide has fetched, by stream id. Used on the main actor only.
@MainActor
final class GuideStore {
    struct Entry {
        var list: [Programme]
        var at: Date
        var full: Bool

        /// Short guide 10 minutes, full table 6 hours, an empty answer 2 minutes.
        func isFresh(_ now: Date = Date()) -> Bool {
            let ttl: TimeInterval = list.isEmpty ? 120 : (full ? 21_600 : 600)
            return now.timeIntervalSince(at) < ttl
        }
    }

    var entries: [String: Entry] = [:]
    var tasks: [String: Task<[Programme], Never>] = [:]
    var offset: Int?

    func store(_ id: String, _ entry: Entry) {
        entries[id] = entry
        if entries.count > 500 {   // the oldest go first
            let oldest = entries.sorted { $0.value.at < $1.value.at }.prefix(entries.count - 450)
            for (k, _) in oldest { entries[k] = nil }
        }
    }

    func reset() {
        entries = [:]
        tasks = [:]
        offset = nil
    }
}

extension Library {
    /// Xtream only: the guide of one channel. The short guide (3 programmes) or the full table; a panel whose short guide
    /// is empty may still have the table. Cached (see `GuideStore.Entry.isFresh`).
    func guide(for channel: Channel, full: Bool) async -> [Programme] {
        guard case .xtream(let host, let account, let password)? = source, let id = Feed.digits(channel.ref) else { return [] }
        if let e = guideStore.entries[id], e.isFresh(), e.full || !full { return e.list }
        let key = id + (full ? "f" : "s")
        if let running = guideStore.tasks[key] { return await running.value }
        let asked = source
        let task = Task { await self.fetchGuide(host: host, account: account, password: password, id: id, full: full, asked: asked) }
        guideStore.tasks[key] = task
        let result = await task.value
        guideStore.tasks[key] = nil
        return result
    }

    private func downloadGuide(host: String, account: String, password: String, id: String, short: Bool) async -> [Programme] {
        let action = short ? "get_short_epg&stream_id=\(id)&limit=3" : "get_simple_data_table&stream_id=\(id)"
        guard let url = Feed.apiURL(host: host, account: account, password: password, action: action),
              let data = try? await get(url), data.count <= 5_000_000 else { return [] }
        return await Task.detached(priority: .utility) { Feed.parseEpg(data) }.value
    }

    private func fetchGuide(host: String, account: String, password: String, id: String, full: Bool, asked: Source?) async -> [Programme] {
        var list = await downloadGuide(host: host, account: account, password: password, id: id, short: !full)
        var gotFull = full
        if list.isEmpty && !full {
            list = await downloadGuide(host: host, account: account, password: password, id: id, short: false)
            gotFull = !list.isEmpty
        }
        guard source == asked else { return list }   // another login in the meantime
        guideStore.store(id, GuideStore.Entry(list: list, at: Date(), full: gotFull))
        guideRev += 1
        return list
    }

    /// Downloads the guides of these channels, 8 at a time, skipping the ones that are fresh. Stops when cancelled.
    func prefetchGuide(_ channels: [Channel], full: Bool = false) async {
        guard isXtream else { return }
        let need = channels.filter { c in
            guard Feed.digits(c.ref) != nil else { return false }
            guard let e = guideStore.entries[c.ref], e.isFresh() else { return true }
            return full && !e.full
        }
        var start = 0
        while start < need.count {
            if Task.isCancelled { return }
            let chunk = Array(need[start..<min(start + 8, need.count)])
            await withTaskGroup(of: Void.self) { group in
                for c in chunk { group.addTask { _ = await self.guide(for: c, full: full) } }
            }
            start += 8
        }
    }

    /// The programme on air and the next one, from what is already fetched; nil when nothing is cached for the channel.
    func now(for channel: Channel, at date: Date = Date()) -> (current: Programme?, next: Programme?)? {
        _ = guideRev   // the screen follows the fetches
        guard let e = guideStore.entries[channel.ref] else { return nil }
        return Programme.nowNext(e.list, at: date)
    }

    /// Everything fetched for a channel so far (empty before the first fetch).
    func cachedGuide(for channel: Channel) -> [Programme] {
        _ = guideRev
        return guideStore.entries[channel.ref]?.list ?? []
    }

    // MARK: Replay

    /// A past programme of a channel whose provider keeps a replay, still inside the days it keeps.
    func canReplay(_ c: Channel, _ p: Programme, now: Date = Date()) -> Bool {
        guard isXtream, c.archiveDays > 0 else { return false }
        let a = p.start.timeIntervalSince1970, z = p.end.timeIntervalSince1970, n = now.timeIntervalSince1970
        return a > 0 && z > a && z - a <= 43_200 && z <= n + 60 && a >= n - Double(c.archiveDays) * 86_400
    }

    /// How far the provider's clock is from UTC (read once from its login answer, 0 when it does not say).
    func providerOffset() async -> Int {
        if let o = guideStore.offset { return o }
        guard case .xtream(let host, let account, let password)? = source,
              let url = Feed.loginURL(host: host, account: account, password: password),
              let data = try? await get(url), let off = Feed.serverOffset(from: data) else { return 0 }
        guideStore.offset = off
        return off
    }

    func replayURL(for c: Channel, programme p: Programme) async -> URL? {
        guard case .xtream(let host, let account, let password)? = source, canReplay(c, p), let id = Feed.digits(c.ref) else { return nil }
        let off = await providerOffset()
        let minutes = Int((p.end.timeIntervalSince(p.start) / 60).rounded(.up))
        guard let u = Feed.replayURL(host: host, account: account, password: password, id: id, start: p.start,
                                     minutes: minutes, offset: off),
              Feed.isWeb(u.absoluteString) else { return nil }
        return u
    }
}
