import XCTest
@testable import IPTV

/// Generated data only: no real playlist, host or login.
final class FeedTests: XCTestCase {
    func testM3UParsesNamesLogosAndGroups() {
        let body = """
        #EXTM3U
        #EXTINF:-1 tvg-id="a" tvg-logo="http://logos.test/a.png" group-title="News",Test News, Live
        http://stream.test/1.m3u8
        #EXTINF:-1 tvg-logo="javascript:alert(1)" group-title="Sport",Test Sport
        https://stream.test/2.m3u8
        #EXTINF:-1,Bad Scheme
        file:///etc/passwd
        """
        let list = Feed.parseM3U(body)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].name, "Test News, Live")
        XCTAssertEqual(list[0].group, "News")
        XCTAssertEqual(list[0].logo, "http://logos.test/a.png")
        XCTAssertEqual(list[1].logo, "")
        XCTAssertEqual(list[1].ref, "https://stream.test/2.m3u8")
    }

    func testOnlyWebAddressesAreAccepted() {
        XCTAssertTrue(Feed.isWeb("http://host.test:8080/x"))
        XCTAssertTrue(Feed.isWeb("https://host.test/x"))
        XCTAssertFalse(Feed.isWeb("file:///x"))
        XCTAssertFalse(Feed.isWeb("javascript:alert(1)"))
        XCTAssertFalse(Feed.isWeb("http://host.test/a b"))
        XCTAssertFalse(Feed.isWeb(""))
    }

    func testXtreamDecodesLooseJSON() {
        let streams = #"[{"stream_id":7,"name":"One","stream_icon":"http://l.test/1.png","category_id":"3"},{"stream_id":"8","name":"Two","stream_icon":"","category_id":4},{"stream_id":"x","name":"Bad"}]"#
        let categories = #"[{"category_id":"3","category_name":"News"},{"category_id":4,"category_name":"Sport"}]"#
        let list = Feed.parseXtream(streams: Data(streams.utf8), categories: Data(categories.utf8))
        XCTAssertEqual(list.map(\.ref), ["7", "8"])
        XCTAssertEqual(list.map(\.group), ["News", "Sport"])
        XCTAssertEqual(list[1].logo, "")
    }

    func testXtreamBadJSONGivesNoChannels() {
        XCTAssertTrue(Feed.parseXtream(streams: Data("nope".utf8), categories: nil).isEmpty)
    }

    func testURLsEscapeTheLogin() {
        XCTAssertEqual(Feed.esc("a b/c&d"), "a%20b%2Fc%26d")
        XCTAssertEqual(Feed.liveURL(host: "http://h.test:80", account: "u s", password: "p/w", id: "5")?.absoluteString,
                       "http://h.test:80/live/u%20s/p%2Fw/5.ts")
        XCTAssertEqual(Feed.apiURL(host: "http://h.test", account: "u", password: "p", action: "get_live_streams")?.absoluteString,
                       "http://h.test/player_api.php?username=u&password=p&action=get_live_streams")
    }

    func testMovieAndEpisodeURLsEscapeTheLogin() {
        XCTAssertEqual(Feed.movieURL(host: "http://h.test:80", account: "u s", password: "p/w", id: "12", ext: "mkv")?.absoluteString,
                       "http://h.test:80/movie/u%20s/p%2Fw/12.mkv")
        XCTAssertEqual(Feed.episodeURL(host: "http://h.test:80", account: "u s", password: "p/w", id: "34", ext: "mp4")?.absoluteString,
                       "http://h.test:80/series/u%20s/p%2Fw/34.mp4")
        XCTAssertEqual(Feed.movieURL(host: "http://h.test", account: "u", password: "p", id: "1", ext: "../x")?.absoluteString,
                       "http://h.test/movie/u/p/1.mp4")
        XCTAssertNil(Feed.movieURL(host: "http://h.test", account: "u", password: "p", id: "1/../2", ext: "mp4"))
    }

    func testSafeExt() {
        XCTAssertEqual(Feed.safeExt("mkv"), "mkv")
        XCTAssertEqual(Feed.safeExt("mp4\n"), "mp4")
        XCTAssertEqual(Feed.safeExt("a/b"), "mp4")
        XCTAssertEqual(Feed.safeExt("toolongext"), "mp4")
        XCTAssertEqual(Feed.safeExt("x"), "mp4")
        XCTAssertEqual(Feed.safeExt(""), "mp4")
        XCTAssertEqual(Feed.safeExt(nil), "mp4")
    }

    func testParseVodMovies() {
        let streams = #"[{"stream_id":10,"name":"Test Film One","stream_icon":"http://img.test/1.jpg","container_extension":"mkv","category_id":"2"},{"stream_id":"11","name":"Test Film Two","stream_icon":"javascript:alert(1)","container_extension":"../../x","category_id":3},{"stream_id":"z","name":"Bad Id"},{"stream_id":12,"name":"  "},{"stream_id":13,"name":"No Category","container_extension":null}]"#
        let categories = #"[{"category_id":"2","category_name":"Drama"},{"category_id":3,"category_name":"Comedy"}]"#
        let list = Feed.parseVod(kind: .movies, streams: Data(streams.utf8), categories: Data(categories.utf8))
        XCTAssertEqual(list.map(\.id), ["10", "11", "13"])
        XCTAssertEqual(list.map(\.name), ["Test Film One", "Test Film Two", "No Category"])
        XCTAssertEqual(list.map(\.group), ["Drama", "Comedy", ""])
        XCTAssertEqual(list.map(\.ext), ["mkv", "mp4", "mp4"])
        XCTAssertEqual(list[0].icon, "http://img.test/1.jpg")
        XCTAssertEqual(list[1].icon, "")
    }

    func testParseVodSeriesUsesCover() {
        let streams = #"[{"series_id":5,"name":"Test Show","cover":"https://img.test/s.jpg","stream_icon":"http://img.test/no.jpg","category_id":"9"},{"series_id":"6","name":"Other Show","cover":"file:///x"}]"#
        let categories = #"[{"category_id":"9","category_name":"Docs"}]"#
        let list = Feed.parseVod(kind: .series, streams: Data(streams.utf8), categories: Data(categories.utf8))
        XCTAssertEqual(list.map(\.id), ["5", "6"])
        XCTAssertEqual(list[0].icon, "https://img.test/s.jpg")
        XCTAssertEqual(list[0].group, "Docs")
        XCTAssertEqual(list[0].ext, "")
        XCTAssertEqual(list[1].icon, "")
        XCTAssertTrue(Feed.parseVod(kind: .series, streams: Data("nope".utf8), categories: nil).isEmpty)
    }

    func testParseSeriesInfoWithDictionaryShape() {
        let json = #"{"info":{},"episodes":{"2":[{"id":"22","episode_num":"1","title":"Two One","container_extension":"mkv","season":2,"info":{"movie_image":"http://img.test/e.jpg"}}],"1":[{"id":"12","episode_num":2,"title":"One Two","container_extension":"bad ext!","info":{}},{"id":11,"episode_num":"1","title":"One One","container_extension":"mp4","info":{"movie_image":"javascript:x"}},{"id":"x","title":"Skipped"}]}}"#
        let seasons = Feed.parseSeriesInfo(Data(json.utf8))
        XCTAssertEqual(seasons.map { $0.season }, [1, 2])
        XCTAssertEqual(seasons[0].episodes.map { $0.id }, ["11", "12"])
        XCTAssertEqual(seasons[0].episodes.map { $0.number }, [1, 2])
        XCTAssertEqual(seasons[0].episodes.map { $0.ext }, ["mp4", "mp4"])
        XCTAssertEqual(seasons[0].episodes[0].image, "")
        XCTAssertEqual(seasons[0].episodes[0].title, "One One")
        XCTAssertEqual(seasons[1].episodes.first?.image, "http://img.test/e.jpg")
        XCTAssertEqual(seasons[1].episodes.first?.ext, "mkv")
    }

    func testParseSeriesInfoWithArrayShape() {
        let json = #"{"episodes":[[{"id":"3","episode_num":2,"title":"B"},{"id":"2","episode_num":1,"title":"A"}],[{"id":"4","episode_num":1,"title":"C"}]]}"#
        let seasons = Feed.parseSeriesInfo(Data(json.utf8))
        XCTAssertEqual(seasons.map { $0.season }, [1, 2])
        XCTAssertEqual(seasons[0].episodes.map { $0.title }, ["A", "B"])
        XCTAssertEqual(seasons[1].episodes.map { $0.id }, ["4"])
        XCTAssertTrue(Feed.parseSeriesInfo(Data(#"{"episodes":[]}"#.utf8)).isEmpty)
        XCTAssertTrue(Feed.parseSeriesInfo(Data("nope".utf8)).isEmpty)
    }

    func testBaseHostCutsExtras() {
        XCTAssertEqual(Feed.baseHost("http://h.test:80/"), "http://h.test:80")
        XCTAssertEqual(Feed.baseHost("http://h.test/player_api.php?username=u"), "http://h.test")
        XCTAssertNil(Feed.baseHost("ftp://h.test"))
    }

    func testWordmarkDropsPrefixAndQualityTags() {
        XCTAssertEqual(Feed.wordmark("|FR| TF1 HD"), "TF1")
        XCTAssertEqual(Feed.wordmark("UK: BBC One 4K"), "BBC One")
        XCTAssertEqual(Feed.wordmark("HD"), "HD")
    }

    func testCleanRemovesControlCharacters() {
        XCTAssertEqual(Feed.clean("a\u{0}b\nc"), "a b c")
        XCTAssertEqual(Feed.clean(String(repeating: "x", count: 500)).count, 200)
    }
}

@MainActor
final class LibraryTests: XCTestCase {
    func testFavoritesAndRecentsSurviveARestart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = Source.m3u(url: "http://list.test/a.m3u")
        let one = Channel(id: 0, name: "One", group: "G", logo: "", ref: "http://s.test/1.m3u8")
        let two = Channel(id: 1, name: "Two", group: "G", logo: "", ref: "http://s.test/2.m3u8")

        let a = Library(directory: dir, source: source)
        a.seed([one, two])
        a.toggleFavorite(two)
        a.watched(one)
        a.watched(two)

        let b = Library(directory: dir, source: source)
        XCTAssertEqual(b.favoriteChannels.map(\.name), ["Two"])
        XCTAssertEqual(b.recentChannels.map(\.name), ["Two", "One"])
        XCTAssertEqual(b.groups.first?.channels.count, 2)
    }

    func testM3UChannelPlaysItsOwnAddress() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = Library(directory: dir, source: .m3u(url: "http://list.test/a.m3u"))
        let c = Channel(id: 0, name: "One", group: "", logo: "", ref: "http://s.test/1.m3u8")
        XCTAssertEqual(lib.url(for: c)?.absoluteString, "http://s.test/1.m3u8")
        XCTAssertNil(lib.url(for: Channel(id: 1, name: "Bad", group: "", logo: "", ref: "file:///x")))
    }
}

@MainActor
final class ResumeTests: XCTestCase {
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private let login = Source.xtream(host: "http://h.test:80", account: "u", password: "p")

    func testRecordGivesProgressAndStartPosition() throws {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = Library(directory: dir, source: login)
        lib.record(key: "m:1", position: 600, length: 6000, ended: false)
        XCTAssertEqual(try XCTUnwrap(lib.progress("m:1")), 0.1, accuracy: 0.0001)
        XCTAssertEqual(lib.startPosition("m:1"), 600)
        XCTAssertNil(lib.progress("m:2"))
        XCTAssertEqual(lib.startPosition("m:2"), 0)
    }

    func testLastNinetySecondsClearThePosition() {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = Library(directory: dir, source: login)
        lib.record(key: "e:1", position: 600, length: 6000, ended: false)
        XCTAssertNotNil(lib.progress("e:1"))
        lib.record(key: "e:1", position: 5950, length: 6000, ended: false)
        XCTAssertNil(lib.progress("e:1"))
        XCTAssertEqual(lib.startPosition("e:1"), 0)
        lib.record(key: "e:2", position: 600, length: 6000, ended: false)
        lib.record(key: "e:2", position: 700, length: 6000, ended: true)
        XCTAssertNil(lib.progress("e:2"))
    }

    func testUnderTenSecondsIsNotKept() {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = Library(directory: dir, source: login)
        lib.record(key: "m:1", position: 9, length: 6000, ended: false)
        XCTAssertNil(lib.progress("m:1"))
        XCTAssertEqual(lib.startPosition("m:1"), 0)
    }

    func testPositionsSurviveARestartAndOnlyThreeHundredAreKept() {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = Library(directory: dir, source: login)
        for n in 0..<305 { a.record(key: "m:\(n)", position: 100, length: 6000, ended: false) }
        XCTAssertEqual(a.resume.count, 300)
        let b = Library(directory: dir, source: login)
        XCTAssertEqual(b.resume.count, 300)
    }

    func testFilmAndEpisodeAddressesNeedAnXtreamLogin() {
        let dir = makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let film = VodItem(id: "7", name: "Test Film", group: "", icon: "", ext: "mkv")
        let episode = Episode(id: "8", season: 1, number: 1, title: "Test", image: "", ext: "mp4")
        let xtream = Library(directory: dir, source: login)
        XCTAssertEqual(xtream.url(forMovie: film)?.absoluteString, "http://h.test:80/movie/u/p/7.mkv")
        XCTAssertEqual(xtream.url(forEpisode: episode)?.absoluteString, "http://h.test:80/series/u/p/8.mp4")
        let m3u = Library(directory: makeDirectory(), source: .m3u(url: "http://list.test/a.m3u"))
        XCTAssertNil(m3u.url(forMovie: film))
        XCTAssertNil(m3u.url(forEpisode: episode))
    }
}
