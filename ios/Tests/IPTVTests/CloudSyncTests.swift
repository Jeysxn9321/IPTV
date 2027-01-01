import XCTest
@testable import IPTV

/// Generated data only: no real playlist, host or login.
final class SyncMergeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var t: Double { now.timeIntervalSince1970 }

    func testTwoDevicesKeepBothSidesAndTheNewestWins() {
        let a: SyncList = ["1": SyncEntry(at: t - 100), "m:5": SyncEntry(at: t - 50, position: 300, length: 6000)]
        let b: SyncList = ["2": SyncEntry(at: t - 90), "m:5": SyncEntry(at: t - 10, position: 900, length: 6000)]
        let ab = SyncMerge.merge(a, b, cap: 10, now: now)
        XCTAssertEqual(ab, SyncMerge.merge(b, a, cap: 10, now: now))
        XCTAssertEqual(Set(ab.keys), ["1", "2", "m:5"])
        XCTAssertEqual(ab["m:5"]?.position, 900)
    }

    func testARemovalHoldsUntilSomethingNewerAndIsPrunedAfterSixtyDays() {
        let kept: SyncList = ["1": SyncEntry(at: t - 100)]
        let gone: SyncList = ["1": SyncEntry(at: t - 10, removed: true)]
        XCTAssertEqual(SyncMerge.merge(kept, gone, cap: 10, now: now)["1"]?.isRemoved, true)
        XCTAssertEqual(SyncMerge.merge(gone, kept, cap: 10, now: now)["1"]?.isRemoved, true)
        let again: SyncList = ["1": SyncEntry(at: t)]
        XCTAssertEqual(SyncMerge.merge(gone, again, cap: 10, now: now)["1"]?.isRemoved, false)
        let old: SyncList = ["1": SyncEntry(at: t - 61 * 86_400, removed: true)]
        XCTAssertTrue(SyncMerge.merge(old, [:], cap: 10, now: now).isEmpty)
    }

    func testCapsKeepTheNewest() {
        var list = SyncList()
        for n in 0..<400 { list["\(n)"] = SyncEntry(at: Double(n)) }
        for kind in SyncKind.allCases {
            let out = SyncMerge.merge(list, [:], cap: kind.cap, now: now)
            XCTAssertEqual(out.count, kind.cap)
            XCTAssertNotNil(out["399"])
            XCTAssertNil(out["\(399 - kind.cap)"])
        }
        XCTAssertEqual(SyncKind.favorites.cap, 300)
        XCTAssertEqual(SyncKind.recents.cap, 50)
        XCTAssertEqual(SyncKind.resume.cap, 200)
    }

    func testScopesAndChannelNames() {
        let a = Source.xtream(host: "http://h.test:80", account: "first", password: "p")
        let sameElsewhere = Source.xtream(host: "http://H.test", account: "first", password: "other")
        let b = Source.xtream(host: "http://h.test:80", account: "second", password: "p")
        XCTAssertEqual(SyncKeys.scope(a), SyncKeys.scope(sameElsewhere))
        XCTAssertNotEqual(SyncKeys.scope(a), SyncKeys.scope(b))
        XCTAssertEqual(SyncKeys.channel("42", a), "42")
        let list = Source.m3u(url: "http://list.test/get.php?username=first&password=secret9")
        let name = SyncKeys.channel("http://s.test/live/first/secret9/1.ts", list)
        XCTAssertTrue(SyncKeys.isValid(name, .favorites), name)
        // the account and the password are not even part of what is hashed
        XCTAssertEqual(name, SyncKeys.channel("http://s.test/live/*/*/1.ts", list))
        XCTAssertFalse(SyncKeys.isValid("http://s.test/1", .favorites))
        XCTAssertFalse(SyncKeys.isValid("m:http://s.test/1", .resume))
    }
}

/// A pretend iCloud shared by the "devices".
private final class FakeStore: CloudStore {
    var values: [String: Data] = [:]
    func read(_ key: String) -> Data? { values[key] }
    func write(_ data: Data, _ key: String) { values[key] = data }
    func refresh() {}
    var text: String { values.keys.sorted().map { $0 + String(decoding: values[$0] ?? Data(), as: UTF8.self) }.joined() }
}

@MainActor
final class CloudSyncTests: XCTestCase {
    private let login = Source.xtream(host: "http://provider.test:80", account: "zedtester", password: "qwpass77")
    private var folders: [URL] = []

    override func setUp() async throws { UserDefaults.standard.removeObject(forKey: CloudSync.settingKey) }
    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: CloudSync.settingKey)
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    private func device(_ store: FakeStore, _ source: Source? = nil) -> Library {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        folders.append(dir)
        return Library(directory: dir, source: source ?? login, store: store)
    }

    private func channel(_ ref: String, _ i: Int = 0) -> Channel {
        Channel(id: i, name: "C" + "\(i)", group: "G", logo: "http://logo.test/a.png", ref: ref)
    }

    func testFavoritesRecentsAndPositionsReachTheOtherDeviceAndARemovalStays() {
        let store = FakeStore()
        let a = device(store), b = device(store)
        let one = channel("1"), two = channel("2", 1)
        a.seed([one, two]); b.seed([one, two])
        a.toggleFavorite(one)
        a.watched(two)
        a.record(key: "e:9", position: 600, length: 3000, ended: false, seriesID: "50", title: "Show", season: 2, episode: 5)
        a.syncNow(); b.syncNow()
        XCTAssertEqual(b.favorites, ["1"])
        XCTAssertEqual(b.recents, ["2"])
        XCTAssertEqual(b.resume["e:9"]?.position, 600)
        XCTAssertEqual(b.resume["e:9"]?.seriesID, "50")
        b.toggleFavorite(one)
        b.record(key: "e:9", position: 2990, length: 3000, ended: true)
        b.syncNow(); a.syncNow()
        XCTAssertTrue(a.favorites.isEmpty)
        XCTAssertNil(a.resume["e:9"])
        a.syncNow(); b.syncNow()
        XCTAssertTrue(b.favorites.isEmpty, "a removed favorite does not come back")
    }

    func testAnotherLoginDoesNotSeeThem() {
        let store = FakeStore()
        let a = device(store)
        let other = device(store, .xtream(host: "http://provider.test:80", account: "someoneelse", password: "p"))
        a.seed([channel("1")]); other.seed([channel("1")])
        a.toggleFavorite(channel("1"))
        a.syncNow(); other.syncNow()
        XCTAssertTrue(other.favorites.isEmpty)
    }

    func testNoAddressNorLoginInICloud() {
        let store = FakeStore()
        let a = device(store)
        a.seed([channel("1")])
        a.toggleFavorite(channel("1"))
        a.watched(channel("1"))
        a.record(key: "m:3", position: 600, length: 6000, ended: false, title: "http://provider.test/movie/zedtester/qwpass77/3.mp4")
        a.record(key: "m:4", position: 600, length: 6000, ended: false, title: "Film by zedtester")
        a.syncNow()
        let ref = "http://provider.test/live/zedtester/qwpass77/7.ts"
        let list = device(store, .m3u(url: "http://provider.test/get.php?username=zedtester&password=qwpass77"))
        list.seed([channel(ref)])
        list.toggleFavorite(channel(ref))
        list.watched(channel(ref))
        list.syncNow()
        XCTAssertFalse(store.values.isEmpty)
        for word in ["http", "://", "zedtester", "qwpass77", "provider.test", "logo.test"] {
            XCTAssertFalse(store.text.contains(word), word)
        }
        // a second device with the same playlist finds the channel again from its own list
        let again = device(store, .m3u(url: "http://provider.test/get.php?username=zedtester&password=qwpass77"))
        again.seed([channel(ref)])
        again.syncNow()
        XCTAssertEqual(again.favorites, [ref])
    }

    func testNothingIsWrittenWhenTheSettingIsOff() {
        UserDefaults.standard.set(false, forKey: CloudSync.settingKey)
        let store = FakeStore()
        let a = device(store)
        a.seed([channel("1")])
        a.toggleFavorite(channel("1"))
        a.syncNow()
        XCTAssertTrue(store.values.isEmpty)
    }
}
