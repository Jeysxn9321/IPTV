import XCTest
@testable import IPTV

/// Generated data only: no real playlist, host or login.
final class GuideParsingTests: XCTestCase {
    private func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

    func testEpgDecodesTitlesTimestampsAndDropsBadRows() {
        let json = """
        {"epg_listings":[
          {"start_timestamp":"1700003600","stop_timestamp":"1700007200","title":"\(b64("Evening News"))"},
          {"start_timestamp":1700000000,"stop_timestamp":1700003600,"title":"\(b64("Morning Show"))"},
          {"start_timestamp":"1700007200","stop_timestamp":"1700010800","title":"News"},
          {"start_timestamp":"1700010800","stop_timestamp":"1700010800","title":"Zero length"},
          {"start_timestamp":"1700011000","stop_timestamp":"1700010000","title":"Ends first"},
          {"start_timestamp":"x","stop_timestamp":"1700010800","title":"Bad start"},
          {"stop_timestamp":"1700010800","title":"No start"},
          {"start_timestamp":"1700011000","stop_timestamp":"1700014000","title":""},
          "junk"
        ]}
        """
        let list = Feed.parseEpg(Data(json.utf8))
        XCTAssertEqual(list.map(\.title), ["Morning Show", "Evening News", "News"])   // base64 decoded, plain kept, sorted by start
        XCTAssertEqual(list[0].start, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(list[0].end, Date(timeIntervalSince1970: 1_700_003_600))
        XCTAssertEqual(list[1].start, Date(timeIntervalSince1970: 1_700_003_600))
    }

    func testEpgCleansTitlesAndIgnoresBadDocuments() {
        let json = #"{"epg_listings":[{"start_timestamp":"1700000000","stop_timestamp":"1700003600","title":"A\u0007B  "}]}"#
        XCTAssertEqual(Feed.parseEpg(Data(json.utf8)).map(\.title), ["A B"])
        XCTAssertTrue(Feed.parseEpg(Data("nope".utf8)).isEmpty)
        XCTAssertTrue(Feed.parseEpg(Data(#"{"epg_listings":"x"}"#.utf8)).isEmpty)
        XCTAssertTrue(Feed.parseEpg(Data("{}".utf8)).isEmpty)
    }

    func testEpgKeepsAtMostTwoThousand() {
        var rows: [String] = []
        for n in 0..<2100 {
            let s = 1_700_000_000 + n * 60
            rows.append(#"{"start_timestamp":\#(s),"stop_timestamp":\#(s + 30),"title":"Show \#(n)"}"#)
        }
        let json = #"{"epg_listings":["# + rows.joined(separator: ",") + "]}"
        XCTAssertEqual(Feed.parseEpg(Data(json.utf8)).count, 2000)
    }

    func testNowAndNext() {
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        let a = Programme(start: t.addingTimeInterval(-3600), end: t.addingTimeInterval(-600), title: "A")
        let b = Programme(start: t.addingTimeInterval(-600), end: t.addingTimeInterval(600), title: "B")
        let c = Programme(start: t.addingTimeInterval(600), end: t.addingTimeInterval(3600), title: "C")
        let r = Programme.nowNext([a, b, c], at: t)
        XCTAssertEqual(r.current?.title, "B")
        XCTAssertEqual(r.next?.title, "C")
        XCTAssertEqual(b.fraction(at: t), 0.5, accuracy: 0.0001)
        XCTAssertNil(Programme.nowNext([a], at: t).current)
    }

    func testGuideCacheLifetimes() {
        let p = Programme(start: Date(), end: Date().addingTimeInterval(60), title: "P")
        func entry(_ list: [Programme], full: Bool, age: TimeInterval) -> GuideStore.Entry {
            GuideStore.Entry(list: list, at: Date().addingTimeInterval(-age), full: full)
        }
        XCTAssertTrue(entry([], full: false, age: 100).isFresh())       // empty: 2 minutes
        XCTAssertFalse(entry([], full: false, age: 130).isFresh())
        XCTAssertTrue(entry([p], full: false, age: 500).isFresh())      // short: 10 minutes
        XCTAssertFalse(entry([p], full: false, age: 700).isFresh())
        XCTAssertTrue(entry([p], full: true, age: 20_000).isFresh())    // full: 6 hours
        XCTAssertFalse(entry([p], full: true, age: 22_000).isFresh())
    }
}

final class ReplayTests: XCTestCase {
    // 1_700_000_000 is 2023-11-14 22:13:20 UTC
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testReplayURLUsesTheProvidersClockAndLength() {
        XCTAssertEqual(Feed.replayURL(host: "http://h.test:80", account: "u s", password: "p/w", id: "5", start: start, minutes: 45)?.absoluteString,
                       "http://h.test:80/timeshift/u%20s/p%2Fw/45/2023-11-14:22-13/5.ts")
        // a provider two hours ahead of UTC: the next day, 00:13
        XCTAssertEqual(Feed.replayURL(host: "http://h.test", account: "u", password: "p", id: "5", start: start, minutes: 60, offset: 7200)?.absoluteString,
                       "http://h.test/timeshift/u/p/60/2023-11-15:00-13/5.ts")
        // a provider five and a half hours behind
        XCTAssertEqual(Feed.replayURL(host: "http://h.test", account: "u", password: "p", id: "5", start: start, minutes: 60, offset: -19_800)?.absoluteString,
                       "http://h.test/timeshift/u/p/60/2023-11-14:16-43/5.ts")
    }

    func testReplayURLRefusesBadInput() {
        XCTAssertNil(Feed.replayURL(host: "http://h.test", account: "u", password: "p", id: "x", start: start, minutes: 30))
        XCTAssertNil(Feed.replayURL(host: "http://h.test", account: "u", password: "p", id: "5", start: start, minutes: 0))
    }

    func testServerOffsetFromTheLoginAnswer() {
        let ahead = #"{"user_info":{},"server_info":{"timestamp_now":1700000000,"time_now":"2023-11-15 00:13:20"}}"#
        XCTAssertEqual(Feed.serverOffset(from: Data(ahead.utf8)), 7200)
        let text = #"{"server_info":{"timestamp_now":"1700000000","time_now":"2023-11-14 22:13:25"}}"#
        XCTAssertEqual(Feed.serverOffset(from: Data(text.utf8)), 0)   // a few seconds of drift round to nothing
        let wild = #"{"server_info":{"timestamp_now":1700000000,"time_now":"2023-11-20 22:13:20"}}"#
        XCTAssertEqual(Feed.serverOffset(from: Data(wild.utf8)), 0)   // more than 14 hours is not a time zone
        XCTAssertNil(Feed.serverOffset(from: Data("{}".utf8)))
    }

    @MainActor
    func testReplayNeedsAnArchiveAndTheDaysItKeeps() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = Library(directory: dir, source: .xtream(host: "http://h.test:80", account: "u", password: "p"))
        let now = Date()
        let kept = Channel(id: 0, name: "A", group: "G", logo: "", ref: "5", archiveDays: 3)
        let none = Channel(id: 1, name: "B", group: "G", logo: "", ref: "6")
        let recent = Programme(start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-5400), title: "P")
        let old = Programme(start: now.addingTimeInterval(-4 * 86_400), end: now.addingTimeInterval(-4 * 86_400 + 1800), title: "O")
        let future = Programme(start: now.addingTimeInterval(600), end: now.addingTimeInterval(3600), title: "F")
        XCTAssertTrue(lib.canReplay(kept, recent, now: now))
        XCTAssertFalse(lib.canReplay(kept, old, now: now))
        XCTAssertFalse(lib.canReplay(kept, future, now: now))
        XCTAssertFalse(lib.canReplay(none, recent, now: now))
        let m3u = Library(directory: dir.appendingPathComponent("m"), source: .m3u(url: "http://list.test/a.m3u"))
        XCTAssertFalse(m3u.canReplay(kept, recent, now: now))
    }
}

/// Answers every request from a table, so the guide can be tested with no network.
final class StubProtocol: URLProtocol {
    static var bodies: [String: String] = [:]   // a word of the query -> the answer

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let query = url.query ?? ""
        var body = "{}"
        for (word, answer) in StubProtocol.bodies where query.contains(word) { body = answer }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class GuideFetchTests: XCTestCase {
    func testShortGuideFallsBackToTheFullTable() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let now = Int(Date().timeIntervalSince1970)
        StubProtocol.bodies = [
            "get_short_epg": #"{"epg_listings":[]}"#,
            "get_simple_data_table": #"{"epg_listings":[{"start_timestamp":\#(now - 600),"stop_timestamp":\#(now + 600),"title":"Live Show"}]}"#,
        ]
        defer { StubProtocol.bodies = [:] }
        let lib = Library(directory: dir, session: URLSession(configuration: config),
                          source: .xtream(host: "http://h.test:80", account: "u", password: "p"))
        let channel = Channel(id: 0, name: "A", group: "G", logo: "", ref: "42")
        XCTAssertNil(lib.now(for: channel))   // nothing fetched yet
        let list = await lib.guide(for: channel, full: false)
        XCTAssertEqual(list.map(\.title), ["Live Show"])
        XCTAssertEqual(lib.now(for: channel)?.current?.title, "Live Show")
        XCTAssertNil(lib.now(for: channel)?.next)
        // a channel of an M3U playlist has no guide
        let m3u = Library(directory: dir.appendingPathComponent("m"), source: .m3u(url: "http://list.test/a.m3u"))
        let none = await m3u.guide(for: channel, full: false)
        XCTAssertTrue(none.isEmpty)
    }
}

final class CountryAndLanguageTests: XCTestCase {
    func testPrefixesGiveCountryAndSureLanguage() {
        let fr = Geo.info(group: "|FR| Sport")
        XCTAssertEqual(fr.country, "France")
        XCTAssertEqual(fr.language, "French")
        XCTAssertEqual(Geo.info(group: "FR| News").country, "France")
        XCTAssertEqual(Geo.info(group: "  | DE | Cinema").country, "Germany")
        let at = Geo.info(group: "AT| Film")
        XCTAssertEqual(at.country, "Austria")
        XCTAssertEqual(at.language, "German")
        let alb = Geo.info(group: "ALB| Top")
        XCTAssertEqual(alb.country, "Albania")
        XCTAssertEqual(alb.language, "Albanian")
    }

    func testUKIsGreatBritainAndEnglish() {
        let uk = Geo.info(group: "UK| Movies")
        XCTAssertEqual(uk.country, "United Kingdom")
        XCTAssertEqual(uk.language, "English")
    }

    func testContinentsAndProviderCodesGiveNoCountry() {
        for code in ["EU", "NA", "AS", "AF", "AM", "SA", "SD", "LA", "ME", "CC", "TV"] {
            XCTAssertEqual(Geo.info(group: "\(code)| Sport").country, "", code)
        }
        let eu = Geo.info(group: "EU| Sport")
        XCTAssertEqual(eu.language, "")
        // AR is Arabic, not Argentina
        let ar = Geo.info(group: "|AR| Bein")
        XCTAssertEqual(ar.country, "")
        XCTAssertEqual(ar.language, "Arabic")
    }

    func testOtherGroupNamesSayNothing() {
        XCTAssertEqual(Geo.info(group: "Sport").country, "")
        XCTAssertEqual(Geo.info(group: "fr| news").country, "")        // capitals only
        XCTAssertEqual(Geo.info(group: "FRANCE| news").country, "")    // two or three letters, then a pipe
        XCTAssertEqual(Geo.info(group: "XX| news").country, "")        // not a real country
        XCTAssertEqual(Geo.info(group: "").language, "")
    }

    func testAttributeValuesBecomeNames() {
        XCTAssertEqual(Geo.values(of: "US;gb", country: true), "United States;United Kingdom")
        XCTAssertEqual(Geo.values(of: "en,fr", country: false), "English;French")
        XCTAssertEqual(Geo.values(of: " Spanish ; ", country: false), "Spanish")
        XCTAssertEqual(Geo.values(of: "", country: true), "")
        XCTAssertEqual(Geo.values(of: String(repeating: "x", count: 100), country: false).count, 40)
    }

    func testM3UReadsAttributesThenGroupPrefix() {
        let body = """
        #EXTM3U
        #EXTINF:-1 tvg-country="FR" tvg-language="fr" group-title="X",One
        http://s.test/1
        #EXTINF:-1 group-title="|DE| Sport",Two
        http://s.test/2
        #EXTINF:-1 group-title="Plain",Three
        http://s.test/3
        """
        let list = Feed.parseM3U(body)
        XCTAssertEqual(list.map(\.country), ["France", "Germany", ""])
        XCTAssertEqual(list.map(\.language), ["French", "German", ""])
    }

    func testXtreamReadsGroupPrefixAndReplayDays() {
        let streams = """
        [{"stream_id":1,"name":"A","category_id":"1","tv_archive":1,"tv_archive_duration":"7"},
         {"stream_id":2,"name":"B","category_id":"1","tv_archive":0,"tv_archive_duration":5},
         {"stream_id":3,"name":"C","category_id":"1","tv_archive":"1","tv_archive_duration":45},
         {"stream_id":4,"name":"D","category_id":"1","tv_archive":1,"tv_archive_duration":99999},
         {"stream_id":5,"name":"E","category_id":"2"}]
        """
        let cats = #"[{"category_id":"1","category_name":"FR| Sport"},{"category_id":"2","category_name":"Plain"}]"#
        let list = Feed.parseXtream(streams: Data(streams.utf8), categories: Data(cats.utf8))
        XCTAssertEqual(list.map(\.archiveDays), [7, 0, 30, 0, 0])
        XCTAssertEqual(list.map(\.country), ["France", "France", "France", "France", ""])
        XCTAssertEqual(list.map(\.language), ["French", "French", "French", "French", ""])
    }
}

final class LogoTests: XCTestCase {
    private let set = LogoSet(paths: [
        "france/tf1-fr.png",
        "united-kingdom/bbc-one-uk.png",
        "united-kingdom/hd/bbc-one-uk.png",
        "ireland/bbc-one-ie.png",
        "spain/movistar-es.png",
        "spain/eurosport-1-es.png",
    ])

    func testTokensDropPrefixesAndQualityTags() {
        XCTAssertEqual(LogoSet.tokens("|FR| TF1 HD"), ["tf1"])
        XCTAssertEqual(LogoSet.tokens("UK: BBC One 4K"), ["bbc", "one"])
        XCTAssertEqual(LogoSet.tokens("[4K] Canal+ Sport FHD"), ["canal", "plus", "sport"])
        XCTAssertEqual(LogoSet.tokens("Café Müller 1080p"), ["cafe", "muller"])
        XCTAssertEqual(LogoSet.tokens(""), [])
    }

    func testFindsTheNamedLogoOwnCountryFirst() {
        XCTAssertEqual(set.find("|FR| TF1 HD", wanted: ["france"]), "france/tf1-fr.png")
        XCTAssertEqual(set.find("UK: BBC One 4K", wanted: ["united-kingdom"]), "united-kingdom/bbc-one-uk.png")   // the plain file, not the /hd/ copy
        XCTAssertEqual(set.find("BBC One", wanted: ["ireland"]), "ireland/bbc-one-ie.png")
        XCTAssertEqual(set.find("BBCOne", wanted: ["united-kingdom"]), "united-kingdom/bbc-one-uk.png")   // spaces ignored
    }

    func testFindsTheNearestLogoForALongerName() {
        // words are dropped from the end: "Movistar Liga de Campeones" -> "Movistar"
        XCTAssertEqual(set.find("Movistar Liga de Campeones", wanted: ["spain"]), "spain/movistar-es.png")
        // the brand with another number: "Eurosport 360" -> "Eurosport 1"
        XCTAssertEqual(set.find("Eurosport 360", wanted: ["spain"]), "spain/eurosport-1-es.png")
        XCTAssertEqual(set.find("Totally Unknown Channel", wanted: ["france"]), "")
    }

    func testPicturePathsAndAddresses() {
        let tree = #"{"tree":[{"path":"README.md"},{"path":"countries/france/tf1-fr.png"},{"path":"countries/spain/a_b+c.png"},{"path":"countries/spain/readme.txt"}]}"#
        XCTAssertEqual(LogoSet.parsePaths(tree), ["france/tf1-fr.png", "spain/a_b+c.png"])
        XCTAssertEqual(LogoSet.pictureURL("spain/a_b+c.png")?.absoluteString,
                       "https://raw.githubusercontent.com/tv-logo/tv-logos/main/countries/spain/a_b%2Bc.png")
    }

    private func channel(_ i: Int, _ name: String, _ logo: String) -> Channel {
        Channel(id: i, name: name, group: "G", logo: logo, ref: "\(i)")
    }

    func testALogoSharedByManyBrandsIsCleared() {
        let shared = "http://l.test/4k.png"
        let names = ["Alpha One", "Beta Two", "Gamma Three", "Delta Four", "Epsilon Five", "Zeta Six"]
        let list = names.enumerated().map { channel($0.offset, $0.element, shared) }
        XCTAssertTrue(LogoSet.clearGeneric(list).allSatisfy { $0.logo.isEmpty })
        // five channels is not enough
        XCTAssertTrue(LogoSet.clearGeneric(Array(list.prefix(5))).allSatisfy { $0.logo == shared })
        // six names of one brand (only quality tags differ) is that brand's own logo
        let one = ["Alpha HD", "Alpha FHD", "Alpha 4K", "Alpha SD", "Alpha HEVC", "Alpha RAW"].enumerated().map { channel($0.offset, $0.element, shared) }
        XCTAssertTrue(LogoSet.clearGeneric(one).allSatisfy { $0.logo == shared })
        // other logos are left alone
        let mixed = list + [channel(9, "Own", "http://l.test/own.png")]
        XCTAssertEqual(LogoSet.clearGeneric(mixed).last?.logo, "http://l.test/own.png")
    }
}

@MainActor
final class FilterTests: XCTestCase {
    private func makeLibrary() -> (Library, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lib = Library(directory: dir, source: .m3u(url: "http://list.test/a.m3u"))
        lib.seed([
            Channel(id: 0, name: "A", group: "G", logo: "", ref: "http://s.test/a", country: "France", language: "French"),
            Channel(id: 1, name: "B", group: "G", logo: "", ref: "http://s.test/b", country: "Germany", language: "German"),
            Channel(id: 2, name: "C", group: "H", logo: "", ref: "http://s.test/c", country: "France", language: "French"),
            Channel(id: 3, name: "D", group: "H", logo: "", ref: "http://s.test/d", country: "Spain;France", language: "Spanish"),
        ])
        return (lib, dir)
    }

    /// The picks live in UserDefaults: leave none behind.
    private func forgetPicks() {
        for kind in FilterKind.allCases { UserDefaults.standard.removeObject(forKey: Library.filterKey(kind)) }
    }

    func testValuesAreSortedAndPicksNarrowEverything() {
        let (lib, dir) = makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir); forgetPicks() }
        XCTAssertEqual(lib.values(.country), ["France", "Germany", "Spain"])
        XCTAssertEqual(lib.values(.language), ["French", "German", "Spanish"])
        XCTAssertEqual(lib.values(.category), ["G", "H"])
        XCTAssertEqual(lib.visibleChannels.count, 4)

        lib.pick(.country, "France")
        XCTAssertEqual(lib.visibleChannels.map(\.name), ["A", "C", "D"])   // D has two countries
        XCTAssertEqual(lib.visibleGroups.map(\.name), ["G", "H"])
        XCTAssertEqual(lib.visibleGroups.last?.channels.map(\.name), ["C", "D"])

        lib.pick(.language, "French")
        XCTAssertEqual(lib.visibleChannels.map(\.name), ["A", "C"])

        lib.pick(.country, "")
        lib.pick(.language, "")
        lib.pick(.category, "H")
        XCTAssertEqual(lib.visibleGroups.map(\.name), ["H"])
        XCTAssertEqual(lib.visibleChannels.map(\.name), ["C", "D"])
    }

    func testChannelNumbersDoNotChange() {
        let (lib, dir) = makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir); forgetPicks() }
        let b = Channel(id: 1, name: "B", group: "G", logo: "", ref: "http://s.test/b")
        XCTAssertEqual(lib.number(of: b, fallback: 0), 2)
        lib.pick(.country, "Germany")
        XCTAssertEqual(lib.visibleGroups.first?.channels.map(\.name), ["B"])
        XCTAssertEqual(lib.number(of: b, fallback: 0), 2)   // still its place in the list
    }

    func testEveryNumberLeadsToItsChannel() {
        let (lib, dir) = makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir); forgetPicks() }
        let all = lib.visibleChannels
        XCTAssertEqual(all.map { lib.number(of: $0, fallback: 0) }, Array(1...all.count))
        for c in all { XCTAssertEqual(lib.channel(number: lib.number(of: c, fallback: 0)), c) }
        XCTAssertNil(lib.channel(number: lib.lastNumber + 1))
        XCTAssertNil(lib.channel(number: 0))
    }

    func testPicksAreKeptByNameAndForgottenWhenTheValueIsGone() {
        let (lib, dir) = makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir); forgetPicks() }
        lib.pick(.country, "Spain")
        XCTAssertEqual(UserDefaults.standard.string(forKey: Library.filterKey(.country)), "Spain")
        let again = Library(directory: dir, source: .m3u(url: "http://list.test/a.m3u"))
        XCTAssertEqual(again.picked(.country), "Spain")
        UserDefaults.standard.set("Atlantis", forKey: Library.filterKey(.country))
        let gone = Library(directory: dir, source: .m3u(url: "http://list.test/a.m3u"))
        XCTAssertEqual(gone.picked(.country), "")
        XCTAssertEqual(gone.visibleChannels.count, 4)
    }
}

@MainActor
final class OldCacheTests: XCTestCase {
    func testChannelFromAnOldCacheDecodesWithDefaults() throws {
        let old = #"{"id":3,"name":"A","group":"G","logo":"","ref":"7"}"#
        let c = try JSONDecoder().decode(Channel.self, from: Data(old.utf8))
        XCTAssertEqual(c.ref, "7")
        XCTAssertEqual(c.archiveDays, 0)
        XCTAssertEqual(c.country, "")
        XCTAssertEqual(c.language, "")
    }

    func testNewFieldsRoundTrip() throws {
        let c = Channel(id: 1, name: "N", group: "G", logo: "", ref: "9", archiveDays: 3, country: "France", language: "French")
        let back = try JSONDecoder().decode(Channel.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c)
    }

    func testAnOldLibraryFileGetsCountriesFromItsGroups() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = #"{"channels":[{"id":0,"name":"A","group":"FR| Sport","logo":"","ref":"1"},{"id":1,"name":"B","group":"FR| Sport","logo":"","ref":"2"}],"favorites":[],"recents":[]}"#
        try Data(file.utf8).write(to: dir.appendingPathComponent("library.json"))
        let lib = Library(directory: dir, source: .xtream(host: "http://h.test:80", account: "u", password: "p"))
        XCTAssertEqual(lib.channels.map(\.country), ["France", "France"])
        XCTAssertEqual(lib.channels.map(\.language), ["French", "French"])
        XCTAssertEqual(lib.channels.map(\.archiveDays), [0, 0])
        XCTAssertEqual(lib.values(.country), ["France"])
        UserDefaults.standard.removeObject(forKey: Library.filterKey(.country))
    }
}
