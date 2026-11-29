import SwiftUI
import Observation

/// The open tv-logo/tv-logos picture set: only its file list is downloaded (once), and a channel's name is matched
/// against it on this phone, so no channel name, login or stream address ever leaves it. Same rules as the PC server
/// (Logo-Tokens, Load-LogoSet, Logo-Find, Logo-Best, Logo-Similar, Clear-GenericLogos).
struct LogoSet {
    /// "tf1" -> ["france/tf1-fr.png", ...]
    private(set) var idx: [String: [String]] = [:]
    /// "bbcone" -> "bbc one"
    private(set) var sq: [String: String] = [:]
    /// a word (stemmed) -> the names it is in
    private(set) var tok: [String: [String]] = [:]
    /// the names in the order the file gave them (so ties are always broken the same way)
    private var order: [String] = []

    var isEmpty: Bool { idx.isEmpty }

    static let base = "https://raw.githubusercontent.com/tv-logo/tv-logos/main/countries/"
    private static let tags: Set<String> = ["hd", "fhd", "uhd", "sd", "hdr", "hevc", "h265", "h264", "x265", "raw", "fps", "multi",
                                            "vip", "lq", "hq", "backup", "bkp", "hdtv", "4k", "8k", "2k", "low", "bitrate"]
    private static let generic: Set<String> = ["tv", "channel", "chaine", "sport", "sports", "news", "film", "films", "cinema",
                                               "movies", "the", "de", "la", "le", "les", "el", "of", "and", "plus", "hd", "max"]

    /// "fr", "us" or "int": the country part at the end of a file name.
    static func isCountrySuffix(_ e: String) -> Bool {
        if e == "int" { return true }
        guard e.count == 2 else { return false }
        return e.unicodeScalars.allSatisfy { $0.value >= 97 && $0.value <= 122 }
    }

    /// `paths` look like "france/tf1-fr.png" (the part after `countries/`).
    init(paths: [String]) {
        for p in paths {
            guard p.count >= 6 else { continue }
            let file = p.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? p
            guard file.count > 4 else { continue }
            let dropped: Set<String> = ["", "hd", "hz", "sd", "fhd"]
            let stem = String(file.dropLast(4))
            var t: [String] = stem.split(separator: "-").map { String($0) }.filter { !dropped.contains($0) }
            if t.count > 1, let e = t.last, LogoSet.isCountrySuffix(e) {
                t.removeLast()   // "tf1-fr" is TF1 of France
            }
            if t.isEmpty { continue }
            let key = t.joined(separator: " ")
            if idx[key] == nil {
                sq[key.replacingOccurrences(of: " ", with: "")] = key
                order.append(key)
            }
            idx[key, default: []].append(p)
        }
        for key in order {
            for x in key.split(separator: " ") {
                tok[LogoSet.stem(String(x)), default: []].append(key)
            }
        }
    }

    // MARK: Names

    private static func rx(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let leadBrackets = rx("^\\s*(?:[\\[\\(\\|][^\\]\\)\\|]{1,6}[\\]\\)\\|]\\s*)+")   // "|FR| ", "[4K] "
    private static let leadCode = rx("^\\s*[a-z]{2,3}\\s*[-:|]\\s+")                                 // "FR - ", "UK: "
    private static let timeSplit = rx("\\s*[:|]\\s*\\d")                                              // "PPV 04: PSG vs Lyon 21:00"
    private static let word = rx("[a-z0-9]+")
    private static let dimension = rx("^\\d+(p|i|fps|k)$")

    private static func strip(_ r: NSRegularExpression, _ s: String) -> String {
        r.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
    }

    /// "|FR| TF1 HD" -> ["tf1"]; "UK: BBC One 4K" -> ["bbc", "one"]: the words that name the channel.
    static func tokens(_ name: String) -> [String] {
        var ascii = String.UnicodeScalarView()
        for u in name.decomposedStringWithCompatibilityMapping.unicodeScalars where u.isASCII { ascii.append(u) }
        var s = String(ascii).lowercased()
            .replacingOccurrences(of: "+", with: " plus ")
            .replacingOccurrences(of: "&", with: " and ")
        s = strip(leadBrackets, s)
        s = strip(leadCode, s)
        let ns = s as NSString
        if let m = timeSplit.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
            s = ns.substring(to: m.range.location)
        }
        let whole = s as NSString
        var out: [String] = []
        for m in word.matches(in: s, options: [], range: NSRange(location: 0, length: whole.length)) {
            let t = whole.substring(with: m.range)
            if tags.contains(t) { continue }
            if dimension.firstMatch(in: t, options: [], range: NSRange(location: 0, length: (t as NSString).length)) != nil { continue }
            out.append(t)
        }
        return out
    }

    private static func stem(_ t: String) -> String { t.count > 4 && t.hasSuffix("s") ? String(t.dropLast()) : t }
    private static func isNumber(_ t: String) -> Bool { !t.isEmpty && t.allSatisfy({ $0.isASCII && $0.isNumber }) }

    // MARK: Matching

    private static func near(_ list: [String], _ wanted: [String]) -> Bool {
        for p in list { for w in wanted where p.hasPrefix(w + "/") { return true } }
        return false
    }

    private static func countries(_ list: [String]) -> Int {
        Set(list.compactMap { $0.split(separator: "/").first.map(String.init) }).count
    }

    /// Of a name's candidates: the channel's country first, the plain one before an /hd/ copy, the shortest path.
    static func best(_ list: [String], _ wanted: [String]) -> String? {
        var best: String?
        var bestScore = Int.max
        for p in list {
            var score = p.count
            if p.contains("/hd/") { score += 100_000 }
            if !wanted.contains(where: { p.hasPrefix($0 + "/") }) { score += 1_000_000 }
            if score < bestScore { bestScore = score; best = p }
        }
        return best
    }

    /// No file of that name: the nearest one. The channel's brand word (its first word that is not a generic one) must be in
    /// the file's name, and the file must share a second word or be the bare brand.
    private func similar(_ tokens: [String], _ wanted: [String]) -> String {
        var w: [String] = []
        for x in tokens where !LogoSet.generic.contains(x) {
            let st = LogoSet.stem(x)
            if !w.contains(st) { w.append(st) }
        }
        if w.isEmpty || tok.isEmpty { return "" }
        let brand = w[0]
        if brand.count < (w.count == 1 ? 2 : 4) || LogoSet.isNumber(brand) { return "" }
        guard let keys = tok[brand] else { return "" }
        var bestKey: String?
        var bestScore = 0.0
        var bestWeak = false
        for k in keys {
            let kt = k.split(separator: " ").map(String.init)
            var shared = 0
            for x in kt where w.contains(LogoSet.stem(x)) { shared += 1 }
            var weak = false
            if shared < 2 && kt.count > 1 {
                // only the brand in common: fine when the rest is a number ("Eurosport 360" -> "Eurosport 1")
                var numberRest = true
                for x in kt where LogoSet.stem(x) != brand && !LogoSet.isNumber(x) && !LogoSet.generic.contains(x) {
                    numberRest = false
                    break
                }
                if !(numberRest || (w.count == 1 && LogoSet.stem(kt[0]) == brand)) { continue }
                weak = true
            }
            var score = 2.0 * Double(shared) / Double(w.count + kt.count)
            if score < 0.4 { continue }
            if LogoSet.near(idx[k] ?? [], wanted) { score += 0.3 }
            if score > bestScore { bestScore = score; bestKey = k; bestWeak = weak }
        }
        guard let chosen = bestKey else { return "" }
        let list = idx[chosen] ?? []
        // a file of another country is only taken for a brand known in 3 countries or more
        if (bestWeak || w.count == 1) && !LogoSet.near(list, wanted) && LogoSet.countries(list) < 3 { return "" }
        return LogoSet.best(list, wanted) ?? ""
    }

    /// The set's path for a channel name ("" when there is none). `wanted` are the channel's countries as folder names
    /// ("united-kingdom"), tried first.
    func find(_ name: String, wanted: [String]) -> String {
        var t = LogoSet.tokens(name)
        if t.count > 1 && t[0] == "the" { t.removeFirst() }
        if t.isEmpty { return "" }
        let all = t
        var key = t.joined(separator: " ")
        var list = idx[key]
        if list == nil, let k2 = sq[key.replacingOccurrences(of: " ", with: "")] { list = idx[k2] }
        if let l = list {
            // a short single word ("one", "rtl" of another country) only for its own country or a brand in 3 countries or more
            if t.count > 1 || key.count >= 4 || LogoSet.near(l, wanted) || LogoSet.countries(l) >= 3 {
                return LogoSet.best(l, wanted) ?? ""
            }
            return ""
        }
        // "Sky Sport Bundesliga 3" -> "Sky Sport": words dropped from the end while the rest still names a channel
        while t.count > 1 {
            t.removeLast()
            var allGeneric = true
            for x in t where !LogoSet.generic.contains(x) && !LogoSet.isNumber(x) {
                allGeneric = false
                break
            }
            if allGeneric { break }
            key = t.joined(separator: " ")
            if let l = idx[key] {
                if (LogoSet.near(l, wanted) || LogoSet.countries(l) >= 3) && (t.count > 1 || key.count >= 4) {
                    return LogoSet.best(l, wanted) ?? ""
                }
                break   // that name is only another country's: look for the nearest one
            }
        }
        return similar(all, wanted)
    }

    // MARK: Provider logos shared by many channels

    /// A provider logo that many different channels share (a "4K" tile, a placeholder) says nothing about any of them:
    /// 6 channels or more with one logo address and 4 different names among them. Cleared, so the channel gets the
    /// set's picture or its wordmark.
    static func clearGeneric(_ list: [Channel]) -> [Channel] {
        var count: [String: Int] = [:]
        for c in list where !c.logo.isEmpty { count[c.logo, default: 0] += 1 }
        var shared: [String: Set<String>] = [:]
        for (u, n) in count where n >= 6 { shared[u] = [] }
        if shared.isEmpty { return list }
        var looked: [String: Int] = [:]
        var generic = Set<String>()
        for c in list {
            let u = c.logo
            guard !u.isEmpty, shared[u] != nil, !generic.contains(u) else { continue }
            let n = looked[u, default: 0]
            if n >= 60 { continue }   // 60 names and still fewer than 4 brands: one brand's own logo
            looked[u] = n + 1
            shared[u]?.insert(tokens(c.name).joined(separator: " "))
            if (shared[u]?.count ?? 0) >= 4 { generic.insert(u) }
        }
        if generic.isEmpty { return list }
        var out = list
        for i in out.indices where generic.contains(out[i].logo) { out[i].logo = "" }
        return out
    }

    // MARK: The file list

    /// The paths of the png files under `countries/` in GitHub's tree answer.
    static func parsePaths(_ text: String) -> [String] {
        let r = rx("\"path\":\\s*\"countries/([a-z0-9-]+/[a-z0-9_./+-]+\\.png)\"")
        let ns = text as NSString
        var out: [String] = []
        for m in r.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
            out.append(ns.substring(with: m.range(at: 1)))
        }
        return out
    }

    /// The picture's address: the path's segments percent-encoded.
    static func pictureURL(_ path: String) -> URL? {
        let encoded = path.split(separator: "/").map { Feed.esc(String($0)) }.joined(separator: "/")
        return URL(string: base + encoded)
    }
}

/// Finds the logo-set picture of a channel. The list is read from the disk (or downloaded once, renewed after 30 days)
/// off the main actor; a channel's match is worked out when its tile first asks and then remembered.
@MainActor @Observable
final class LogoCatalog {
    private(set) var rev = 0
    @ObservationIgnored private var index: LogoSet?
    @ObservationIgnored private var picks: [String: String] = [:]   // channel ref -> picture address ("" for none)
    @ObservationIgnored private var running = false
    private let fileURL: URL
    private let session: URLSession

    init(directory: URL, session: URLSession? = nil) {
        fileURL = directory.appendingPathComponent("logoset.txt")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 40
        config.timeoutIntervalForResource = 40
        self.session = session ?? URLSession(configuration: config)
    }

    /// Reads the saved list (if any) and downloads a new one when there is none or it is older than 30 days.
    func start() async {
        guard !running else { return }
        running = true
        defer { running = false }
        let file = fileURL
        let saved = await Task.detached(priority: .utility) { () -> LogoSet? in
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            let paths = text.split(whereSeparator: \.isNewline).map(String.init)
            return paths.isEmpty ? nil : LogoSet(paths: paths)
        }.value
        var current = false
        if let saved = saved {
            index = saved
            picks = [:]
            rev += 1
            if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
               let modified = attrs[.modificationDate] as? Date, Date().timeIntervalSince(modified) < 30 * 86_400 {
                current = true
            }
        }
        if !current { await download() }
    }

    private func download() async {
        guard let url = URL(string: "https://api.github.com/repos/tv-logo/tv-logos/git/trees/main?recursive=1") else { return }
        var request = URLRequest(url: url, timeoutInterval: 40)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= 9_000_000 else { return }
        let paths = await Task.detached(priority: .utility) { () -> [String] in
            LogoSet.parsePaths(String(decoding: data, as: UTF8.self))
        }.value
        guard paths.count >= 500 else { return }   // a real list, not an error page
        Disk.write(Data(paths.joined(separator: "\n").utf8), to: fileURL)
        let built = await Task.detached(priority: .utility) { LogoSet(paths: paths) }.value
        index = built
        picks = [:]
        rev += 1
    }

    /// The channels changed: matches are worked out again.
    func forget() { picks = [:] }

    /// The set's picture for a channel (its own country first), nil when there is none or the list is not here yet.
    func url(for c: Channel) -> URL? {
        _ = rev
        guard let index = index else { return nil }
        if let hit = picks[c.ref] { return hit.isEmpty ? nil : URL(string: hit) }
        let wanted = c.country.split(separator: ";").map {
            $0.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "-")
        }
        let path = index.find(c.name, wanted: wanted)
        let picture = path.isEmpty ? "" : (LogoSet.pictureURL(path)?.absoluteString ?? "")
        picks[c.ref] = picture
        return picture.isEmpty ? nil : URL(string: picture)
    }
}

// MARK: Pictures on tiles

/// A tile's picture: the playlist's own logo, else the logo set's. A logo that fails to load gives way to the set's.
struct LogoImage: View {
    let channel: Channel

    var body: some View {
        if Feed.isWeb(channel.logo), let url = URL(string: channel.logo) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    LogoFrame(image: image)
                case .failure:
                    SetLogoImage(channel: channel)
                default:
                    Color.clear
                }
            }
        } else {
            SetLogoImage(channel: channel)
        }
    }
}

struct SetLogoImage: View {
    let channel: Channel
    @Environment(Library.self) private var library

    var body: some View {
        if let url = library.logos.url(for: channel) {
            AsyncImage(url: url) { phase in
                if let image = phase.image { LogoFrame(image: image) } else { Color.clear }
            }
        }
    }
}

struct LogoFrame: View {
    let image: Image
    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
            image.resizable().scaledToFit().padding(14)
        }
    }
}
