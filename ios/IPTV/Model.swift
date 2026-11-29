import Foundation

/// One channel. `ref` is the Xtream stream id, or the stream URL for an M3U playlist.
/// `archiveDays`, `country` and `language` are newer than the first cache files: they decode to 0 / "" when missing.
/// `country` and `language` hold names joined by ";" ("France", "English;French").
struct Channel: Codable, Hashable, Identifiable {
    var id: Int          // place in the playlist (the PC page's channel number)
    var name: String
    var group: String
    var logo: String
    var ref: String
    var archiveDays: Int
    var country: String
    var language: String

    init(id: Int, name: String, group: String, logo: String, ref: String,
         archiveDays: Int = 0, country: String = "", language: String = "") {
        self.id = id; self.name = name; self.group = group; self.logo = logo; self.ref = ref
        self.archiveDays = archiveDays; self.country = country; self.language = language
    }

    private enum CodingKeys: String, CodingKey { case id, name, group, logo, ref, archiveDays, country, language }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        group = try c.decode(String.self, forKey: .group)
        logo = try c.decode(String.self, forKey: .logo)
        ref = try c.decode(String.self, forKey: .ref)
        let days = try c.decodeIfPresent(Int.self, forKey: .archiveDays) ?? 0
        archiveDays = min(30, max(0, days))
        country = try c.decodeIfPresent(String.self, forKey: .country) ?? ""
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? ""
    }
}

/// One film or one series of an Xtream provider. `ext` is the container extension (films only; "" for a series).
struct VodItem: Codable, Hashable, Identifiable {
    var id: String        // digits
    var name: String
    var group: String
    var icon: String
    var ext: String
}

enum VodKind: String, Codable { case movies, series }

/// One episode of a series.
struct Episode: Codable, Hashable, Identifiable {
    var id: String        // digits
    var season: Int
    var number: Int
    var title: String
    var image: String
    var ext: String
}

/// Where the channels come from. Kept only in the Keychain (it holds the login).
enum Source: Codable, Equatable {
    case xtream(host: String, account: String, password: String)
    case m3u(url: String)
}

enum Feed {
    /// Only http and https addresses are ever fetched or played.
    static func isWeb(_ s: String) -> Bool {
        guard s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, !s.contains("\""),
              let u = URL(string: s), let scheme = u.scheme?.lowercased(), let host = u.host, !host.isEmpty
        else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// Percent-encode everything but A-Z a-z 0-9 - . _ ~ (same as the PC server).
    static func esc(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// Removes control characters and caps the length: playlist text is untrusted.
    static func clean(_ s: String, max: Int = 200) -> String {
        let t = String(s.unicodeScalars.map { $0.value < 32 || $0.value == 127 ? " " : Character($0) }).trimmingCharacters(in: .whitespaces)
        return String(t.prefix(max))
    }

    // MARK: M3U

    static func attribute(_ key: String, in line: String) -> String {
        let needle = key + "=\""
        var from = line.startIndex
        while let r = line.range(of: needle, range: from..<line.endIndex) {
            let startsWord = r.lowerBound == line.startIndex || line[line.index(before: r.lowerBound)].isWhitespace
                || line[line.index(before: r.lowerBound)] == ":"
            if startsWord, let end = line[r.upperBound...].firstIndex(of: "\"") {
                return String(line[r.upperBound..<end])
            }
            from = r.upperBound
        }
        return ""
    }

    /// The name follows the first comma outside quotes, however many attributes come before it.
    static func name(of line: String) -> String {
        var quoted = false
        for i in line.indices {
            let c = line[i]
            if c == "\"" { quoted.toggle() }
            else if c == "," && !quoted { return String(line[line.index(after: i)...]).trimmingCharacters(in: .whitespaces) }
        }
        return ""
    }

    static func parseM3U(_ body: String) -> [Channel] {
        var out: [Channel] = []
        var pending: (name: String, group: String, logo: String, country: String, language: String)?
        var infos: [String: (country: String, language: String)] = [:]   // thousands of channels share a few hundred groups
        for raw in body.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF") {
                var title = Feed.name(of: line)
                if title.isEmpty { title = attribute("tvg-name", in: line) }
                let logo = attribute("tvg-logo", in: line)
                let group = clean(attribute("group-title", in: line))
                var country = Geo.values(of: attribute("tvg-country", in: line), country: true)
                var language = Geo.values(of: attribute("tvg-language", in: line), country: false)
                if country.isEmpty || language.isEmpty {
                    let info = infos[group] ?? Geo.info(group: group)
                    infos[group] = info
                    if country.isEmpty { country = info.country }
                    if language.isEmpty { language = info.language }
                }
                pending = (clean(title), group, isWeb(logo) ? logo : "", country, language)
            } else if !line.isEmpty, !line.hasPrefix("#"), let p = pending {
                if isWeb(line) {
                    out.append(Channel(id: out.count, name: p.name, group: p.group, logo: p.logo, ref: line,
                                       country: p.country, language: p.language))
                }
                pending = nil
            }
        }
        return out
    }

    // MARK: Xtream

    /// Providers type their JSON loosely: a number may come as a string and the other way round.
    struct Loose: Decodable {
        let text: String
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { text = s }
            else if let i = try? c.decode(Int.self) { text = String(i) }
            else if let d = try? c.decode(Double.self), d.isFinite, abs(d) < 1e15 { text = String(Int(d)) }
            else { text = "" }
        }
    }
    struct LiveStream: Decodable {
        let stream_id: Loose?; let name: Loose?; let stream_icon: Loose?; let category_id: Loose?
        let tv_archive: Loose?; let tv_archive_duration: Loose?
    }
    struct Category: Decodable { let category_id: Loose?; let category_name: Loose? }

    static func digits(_ s: String?) -> String? {
        guard let s, !s.isEmpty, s.allSatisfy(\.isASCII), s.allSatisfy(\.isNumber) else { return nil }
        return s
    }

    static func parseXtream(streams: Data, categories: Data?) -> [Channel] {
        guard let list = try? JSONDecoder().decode([LiveStream].self, from: streams) else { return [] }
        var names: [String: String] = [:]
        if let categories, let cats = try? JSONDecoder().decode([Category].self, from: categories) {
            for c in cats { if let id = digits(c.category_id?.text) { names[id] = clean(c.category_name?.text ?? "") } }
        }
        var out: [Channel] = []
        var infos: [String: (country: String, language: String)] = [:]
        for s in list {
            guard let id = digits(s.stream_id?.text) else { continue }
            let icon = s.stream_icon?.text ?? ""
            let group = digits(s.category_id?.text).flatMap { names[$0] } ?? ""
            let info = infos[group] ?? Geo.info(group: group)
            infos[group] = info
            // replay: tv_archive is 1 and tv_archive_duration is the number of days kept (at most 30, as on the PC)
            var days = 0
            if s.tv_archive?.text.trimmingCharacters(in: .whitespaces) == "1",
               let d = digits(s.tv_archive_duration?.text.trimmingCharacters(in: .whitespaces)), d.count <= 3 {
                days = min(Int(d) ?? 0, 30)
            }
            out.append(Channel(id: out.count, name: clean(s.name?.text ?? ""), group: group, logo: isWeb(icon) ? icon : "", ref: id,
                               archiveDays: days, country: info.country, language: info.language))
        }
        return out
    }

    /// Live channels are played as MPEG-TS (`.ts`), which VLC plays.
    static func liveURL(host: String, account: String, password: String, id: String) -> URL? {
        URL(string: "\(host)/live/\(esc(account))/\(esc(password))/\(id).ts")
    }

    /// A container extension is 2 to 5 letters or digits, else "mp4" (playlists are untrusted).
    static func safeExt(_ s: String?) -> String {
        guard let t = s?.trimmingCharacters(in: .whitespaces), (2...5).contains(t.count),
              t.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return "mp4" }
        return t
    }

    static func movieURL(host: String, account: String, password: String, id: String, ext: String) -> URL? {
        guard digits(id) != nil else { return nil }
        return URL(string: "\(host)/movie/\(esc(account))/\(esc(password))/\(id).\(safeExt(ext))")
    }

    static func episodeURL(host: String, account: String, password: String, id: String, ext: String) -> URL? {
        guard digits(id) != nil else { return nil }
        return URL(string: "\(host)/series/\(esc(account))/\(esc(password))/\(id).\(safeExt(ext))")
    }

    static func apiURL(host: String, account: String, password: String, action: String) -> URL? {
        URL(string: "\(host)/player_api.php?username=\(esc(account))&password=\(esc(password))&action=\(action)")
    }

    /// The login answer (no action): its `server_info` tells the provider's clock.
    static func loginURL(host: String, account: String, password: String) -> URL? {
        URL(string: "\(host)/player_api.php?username=\(esc(account))&password=\(esc(password))")
    }

    /// `http://host:port` from whatever was typed (a trailing slash or a `player_api.php?…` link is cut).
    static func baseHost(_ typed: String) -> String? {
        var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: "/player_api.php") { t = String(t[..<r.lowerBound]) }
        while t.hasSuffix("/") { t.removeLast() }
        return isWeb(t) ? t : nil
    }

    // MARK: Films and series (Xtream)

    struct VodStream: Decodable {
        let stream_id: Loose?; let series_id: Loose?; let name: Loose?
        let stream_icon: Loose?; let cover: Loose?
        let container_extension: Loose?; let category_id: Loose?
    }

    static let maxVodItems = 100_000
    static let maxEpisodes = 3000

    private static func picture(_ s: String?) -> String {
        guard let s, s.count <= 2000, isWeb(s) else { return "" }
        return s
    }

    /// Films use stream_id + stream_icon + container_extension; series use series_id + cover.
    static func parseVod(kind: VodKind, streams: Data, categories: Data?) -> [VodItem] {
        guard let list = try? JSONDecoder().decode([VodStream].self, from: streams) else { return [] }
        var names: [String: String] = [:]
        if let categories, let cats = try? JSONDecoder().decode([Category].self, from: categories) {
            for c in cats { if let id = digits(c.category_id?.text) { names[id] = clean(c.category_name?.text ?? "") } }
        }
        var out: [VodItem] = []
        var seen = Set<String>()
        for s in list {
            if out.count >= maxVodItems { break }
            let rawID = kind == .movies ? s.stream_id : s.series_id
            guard let id = digits(rawID?.text), seen.insert(id).inserted else { continue }
            let name = clean(s.name?.text ?? "")
            guard !name.isEmpty else { continue }
            let rawIcon = kind == .movies ? s.stream_icon : s.cover
            let group = digits(s.category_id?.text).flatMap { names[$0] } ?? ""
            let ext = kind == .movies ? safeExt(s.container_extension?.text) : ""
            out.append(VodItem(id: id, name: name, group: group, icon: picture(rawIcon?.text), ext: ext))
        }
        return out
    }

    private static func text(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    private static func int(_ v: Any?) -> Int? {
        let t = text(v).trimmingCharacters(in: .whitespaces)
        if let i = Int(t) { return i }
        if let d = Double(t), d.isFinite, abs(d) < 1e9 { return Int(d) }
        return nil
    }

    /// The "episodes" member is a dictionary keyed by season, or an array of arrays (one per season).
    static func parseSeriesInfo(_ data: Data) -> [(season: Int, episodes: [Episode])] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = root["episodes"] else { return [] }
        var bySeason: [Int: [Episode]] = [:]
        var total = 0
        var seen = Set<String>()

        func add(_ any: Any, fallbackSeason: Int, position: Int) {
            guard total < maxEpisodes, let d = any as? [String: Any],
                  let id = digits(text(d["id"])), seen.insert(id).inserted else { return }
            let info = d["info"] as? [String: Any]
            let season = int(d["season"]) ?? fallbackSeason
            let number = int(d["episode_num"]) ?? (position + 1)
            let episode = Episode(id: id, season: season, number: number, title: clean(text(d["title"])),
                                  image: picture(text(info?["movie_image"])), ext: safeExt(text(d["container_extension"])))
            bySeason[season, default: []].append(episode)
            total += 1
        }

        if let dict = raw as? [String: Any] {
            let keys = dict.keys.sorted { (int($0) ?? Int.max, $0) < (int($1) ?? Int.max, $1) }
            for (k, key) in keys.enumerated() {
                guard let list = dict[key] as? [Any] else { continue }
                for (i, e) in list.enumerated() { add(e, fallbackSeason: int(key) ?? (k + 1), position: i) }
            }
        } else if let list = raw as? [Any] {
            for (k, item) in list.enumerated() {
                if let eps = item as? [Any] {
                    for (i, e) in eps.enumerated() { add(e, fallbackSeason: k + 1, position: i) }
                } else {
                    add(item, fallbackSeason: 1, position: k)
                }
            }
        }

        var out: [(season: Int, episodes: [Episode])] = []
        for season in bySeason.keys.sorted() {
            let sorted = (bySeason[season] ?? []).sorted { a, b in
                a.number != b.number ? a.number < b.number : a.id < b.id
            }
            out.append((season: season, episodes: sorted))
        }
        return out
    }

    // MARK: Names on tiles

    /// "|FR| TF1 HD" -> "TF1", "UK: BBC One 4K" -> "BBC One": the name without its prefix and quality tags.
    static func wordmark(_ name: String) -> String {
        var t = name
        if let r = t.range(of: #"^\s*\|[^|]{1,12}\|\s*"#, options: .regularExpression) { t.removeSubrange(r) }
        else if let r = t.range(of: #"^\s*[A-Za-z]{2,3}\s*[:|]\s*"#, options: .regularExpression) { t.removeSubrange(r) }
        let tags: Set<String> = ["hd", "fhd", "uhd", "sd", "4k", "hdr", "hevc", "h265", "raw", "50fps", "60fps"]
        let words = t.split(separator: " ").filter { !tags.contains($0.lowercased()) }
        let r = words.joined(separator: " ")
        return r.isEmpty ? name : r
    }
}
