import XCTest
@testable import IPTV

/// Generated data only: no real playlist, host or login.
@MainActor
final class Phase2Tests: XCTestCase {
    private let login = Source.xtream(host: "http://h.test:80", account: "u", password: "p")

    private func makeLibrary(_ source: Source? = nil) -> (Library, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (Library(directory: dir, source: source ?? login), dir)
    }

    private func episode(_ id: String, season: Int, number: Int) -> Episode {
        Episode(id: id, season: season, number: number, title: "", image: "", ext: "mp4")
    }

    // MARK: Resume

    func testOldResumeEntriesDecodeWithoutTheNewFields() throws {
        let json = #"{"position":120,"length":3000,"at":700000000}"#
        let r = try JSONDecoder().decode(Resume.self, from: Data(json.utf8))
        XCTAssertEqual(r.position, 120)
        XCTAssertEqual(r.length, 3000)
        XCTAssertNil(r.seriesID)
        XCTAssertNil(r.title)
        XCTAssertNil(r.season)
        XCTAssertNil(r.episode)
    }

    func testResumeKeepsTheSeriesAndPlaceAfterARestart() throws {
        let (a, dir) = makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        a.record(key: "e:9", position: 600, length: 3000, ended: false,
                 seriesID: "50", title: "Test Series", season: 2, episode: 5)
        let b = Library(directory: dir, source: login)
        let r = try XCTUnwrap(b.resume["e:9"])
        XCTAssertEqual(r.seriesID, "50")
        XCTAssertEqual(r.title, "Test Series")
        XCTAssertEqual(r.season, 2)
        XCTAssertEqual(r.episode, 5)
    }

    // MARK: Continue

    func testContinueListIsNewestFirstAndSplitByKind() {
        let (lib, dir) = makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        lib.seedVod(.movies, [VodItem(id: "1", name: "Film One", group: "", icon: "", ext: "mp4"),
                              VodItem(id: "2", name: "Film Two", group: "", icon: "", ext: "mkv")])
        lib.seedVod(.series, [VodItem(id: "50", name: "Show", group: "", icon: "", ext: "")])
        let t0 = 1_700_000_000.0
        lib.record(key: "m:1", position: 600, length: 6000, ended: false, at: Date(timeIntervalSince1970: t0))
        lib.record(key: "m:2", position: 600, length: 6000, ended: false, at: Date(timeIntervalSince1970: t0 + 10))
        lib.record(key: "e:900", position: 300, length: 3000, ended: false,
                   seriesID: "50", title: "Show", season: 2, episode: 5, at: Date(timeIntervalSince1970: t0 + 20))
        lib.record(key: "e:901", position: 300, length: 3000, ended: false,
                   seriesID: "99", title: "Gone", season: 1, episode: 1, at: Date(timeIntervalSince1970: t0 + 30))
        lib.record(key: "m:3", position: 600, length: 6000, ended: false, at: Date(timeIntervalSince1970: t0 + 40))
        lib.record(key: "e:902", position: 300, length: 3000, ended: false, at: Date(timeIntervalSince1970: t0 + 50))
        let films = lib.continueList(.movies)
        XCTAssertEqual(films.map { $0.key }, ["m:2", "m:1"])   // newest first; an unknown film is left out
        let shows = lib.continueList(.series)
        XCTAssertEqual(shows.map { $0.key }, ["e:900"])         // unknown series and entries without a series are left out
        XCTAssertEqual(shows.first?.item.name, "Show")
        XCTAssertEqual(shows.first?.season, 2)
        XCTAssertEqual(shows.first?.episode, 5)
        XCTAssertEqual(shows.first?.progress ?? 0, 0.1, accuracy: 0.0001)
    }

    func testContinueListHoldsTwentyAndSkipsFinishedOnes() {
        let (lib, dir) = makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        var films: [VodItem] = []
        for n in 0..<25 { films.append(VodItem(id: "\(n)", name: "Film \(n)", group: "", icon: "", ext: "mp4")) }
        lib.seedVod(.movies, films)
        for n in 0..<25 {
            lib.record(key: "m:\(n)", position: 600, length: 6000, ended: false, at: Date(timeIntervalSince1970: 1_700_000_000 + Double(n)))
        }
        lib.record(key: "m:24", position: 5990, length: 6000, ended: false)   // in the last 90 s: not left part way
        let list = lib.continueList(.movies)
        XCTAssertEqual(list.count, 20)
        XCTAssertEqual(list.first?.key, "m:23")
        XCTAssertEqual(list.last?.key, "m:4")
    }

    // MARK: Next episode

    func testNextEpisodeInTheSameSeasonThenTheNextSeason() {
        let seasons: [(season: Int, episodes: [Episode])] = [
            (season: 2, episodes: [episode("3", season: 2, number: 1), episode("4", season: 2, number: 2)]),
            (season: 1, episodes: [episode("1", season: 1, number: 1), episode("2", season: 1, number: 2)]),
            (season: 3, episodes: []),
            (season: 4, episodes: [episode("5", season: 4, number: 1)]),
        ]
        XCTAssertEqual(Feed.nextEpisode(after: "1", in: seasons)?.id, "2")    // same season
        XCTAssertEqual(Feed.nextEpisode(after: "2", in: seasons)?.id, "3")    // first of the next season
        XCTAssertEqual(Feed.nextEpisode(after: "4", in: seasons)?.id, "5")    // an empty season is skipped
        XCTAssertNil(Feed.nextEpisode(after: "5", in: seasons))               // the end
        XCTAssertNil(Feed.nextEpisode(after: "nope", in: seasons))
        XCTAssertNil(Feed.nextEpisode(after: "1", in: []))
    }

    func testEpisodeItemKeepsTheSeriesAndPlace() throws {
        let (lib, dir) = makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let show = VodItem(id: "50", name: "Show", group: "", icon: "", ext: "")
        let item = try XCTUnwrap(Player.episodeItem(episode("8", season: 2, number: 5), of: show, start: 0, library: lib))
        XCTAssertEqual(item.key, "e:8")
        XCTAssertEqual(item.seriesID, "50")
        XCTAssertEqual(item.seriesTitle, "Show")
        XCTAssertEqual(item.season, 2)
        XCTAssertEqual(item.episode, 5)
        XCTAssertEqual(item.title, "Show · S2 E5")
        XCTAssertEqual(item.start, 0)
        XCTAssertNil(item.airplayURL)
    }

    // MARK: AirPlay

    func testAirplayAddressOfALiveChannelIsHls() {
        let ts = URL(string: "http://h.test:80/live/u/p/5.ts")!
        XCTAssertEqual(Feed.airplayURL(ts).absoluteString, "http://h.test:80/live/u/p/5.m3u8")
        let (lib, dir) = makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let channel = Channel(id: 0, name: "One", group: "", logo: "", ref: "5")
        XCTAssertEqual(lib.airplayURL(for: channel)?.absoluteString, "http://h.test:80/live/u/p/5.m3u8")
        let m3u = Library(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                          source: .m3u(url: "http://list.test/a.m3u"))
        let own = Channel(id: 0, name: "Own", group: "", logo: "", ref: "http://s.test/1.m3u8")
        XCTAssertNil(m3u.airplayURL(for: own))   // a playlist entry plays from its own address
    }

    func testAirplayAddressOfFilmsAndOtherAddressesIsUnchanged() {
        let film = URL(string: "http://h.test:80/movie/u/p/7.mkv")!
        XCTAssertEqual(Feed.airplayURL(film), film)
        let episode = URL(string: "http://h.test:80/series/u/p/8.mp4")!
        XCTAssertEqual(Feed.airplayURL(episode), episode)
        let query = URL(string: "http://h.test/live/5.ts?token=1")!
        XCTAssertEqual(Feed.airplayURL(query), query)
    }
}
