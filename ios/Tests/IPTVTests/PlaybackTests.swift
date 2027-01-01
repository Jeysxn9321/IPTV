import XCTest
import VLCKit
import AVFoundation
@testable import IPTV

/// The real player on generated pictures (test patterns made with ffmpeg; no channel, no network).
@MainActor
final class PlaybackTests: XCTestCase {
    private var window: UIWindow!

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for _ in 0..<300 where scene.activationState != .foregroundActive { try await Task.sleep(nanoseconds: 100_000_000) }
        print("PLAYBACK scene", scene.activationState.rawValue)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
    }
    override func tearDown() async throws { window.isHidden = true; window = nil }

    private func file(_ name: String, _ ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for: PlaybackTests.self).url(forResource: name, withExtension: ext))
    }
    private func wait(_ what: String, _ seconds: Double = 15, until ok: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !ok() {
            if Date() > end { XCTFail("waited for: \(what)"); return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func testEngineTracksSeekAndStop() async throws {
        let view = FilmPictureView(frame: window.bounds)
        window.rootViewController!.view.addSubview(view)
        let p = VLCEngine.makePlayer()
        view.playerNow = { p }
        p.drawable = view
        p.media = try XCTUnwrap(VLCMedia(url: file("generated", "mkv")))
        p.play()
        try await wait("time") { p.time.intValue > 1000 && p.isPlaying }
        XCTAssertTrue(p.hasVideoOut)
        XCTAssertEqual(p.audioTrackNames.count, 3, "\(p.audioTrackNames)")
        XCTAssertTrue(p.audioTrackNames[2].lowercased().contains("[en"), "\(p.audioTrackNames)")
        XCTAssertEqual(p.videoSubTitlesNames.count, 2, "\(p.videoSubTitlesNames)")
        print("PLAYBACK tracks", p.audioTrackNames, p.videoSubTitlesNames, "pip", PictureView.supported, view.canFloat,
              "views", view.subviews.map { "\(type(of: $0)) \($0.frame)" }, "size", p.videoSize, "length", p.media?.length.intValue ?? -1)
        p.currentAudioTrackIndex = 1
        try await wait("second sound") { p.currentAudioTrackIndex == 1 }
        p.currentVideoSubTitleIndex = 0
        try await wait("subtitles on") { p.currentVideoSubTitleIndex == 0 }
        p.videoFitMode = .larger
        try await Task.sleep(nanoseconds: 2_000_000_000)
        p.currentVideoSubTitleIndex = -1
        try await wait("subtitles off") { p.currentVideoSubTitleIndex == -1 }
        p.time = VLCTime(int: 9000)
        try await wait("seek") { p.time.intValue > 8900 }
        p.pause()
        try await wait("pause") { !p.isPlaying }
        p.play()
        try await wait("resume") { p.isPlaying }
        view.detach()
        var gone = false
        VLCEngine.retire(p) { gone = true }
        try await wait("stopped", 4) { gone }
    }

    func testAnUnusedPlayerIsLetGo() async throws {
        var gone = false
        VLCEngine.retire(VLCEngine.makePlayer()) { gone = true }
        try await wait("unused player", 3) { gone }
    }

    func testFilmStartsWhereAskedAndEnds() async throws {
        let item = PlayItem(url: try file("generated", "mkv"), title: "Film", number: 0, start: 6, key: "film")
        let vc = PlayerViewController(items: [item], index: 0, live: false, audioLanguage: "eng")
        var end: (Double, Double, Bool)?
        vc.onProgress = { _, pos, len, ended in end = (pos, len, ended) }
        vc.modalPresentationStyle = .fullScreen
        window.rootViewController!.present(vc, animated: false)
        let opened = Date()
        var shown: [String] = []
        func clocks(_ v: UIView) -> [String] { ((v as? UILabel)?.text.map { [$0] } ?? []) + v.subviews.flatMap(clocks) }
        try await wait("the film's own end", 30) {
            if end == nil, let t = clocks(vc.view).first(where: { $0.hasPrefix("0:") }), shown.last != t { shown.append(t) }
            return end?.2 == true
        }
        print("PLAYBACK clock", shown)
        XCTAssertFalse(shown.contains { ["0:01", "0:02", "0:03", "0:04"].contains($0) }, "\(shown)")   // it did start at 6 s
        print("PLAYBACK end", end as Any, "after", Date().timeIntervalSince(opened))
        XCTAssertGreaterThan(end?.0 ?? 0, 11)                            // the film's own time, not the time since the resume point
        try await wait("the player closes") { self.window.rootViewController!.presentedViewController == nil }
    }

    /// Where the simulator has it (iPad): the system's small window opens from the player's view and closes again.
    func testPictureInPictureFilm() async throws { try await smallWindow(FilmPictureView(frame: CGRect(x: 0, y: 0, width: 640, height: 360))) }
    func testPictureInPictureChannel() async throws { try await smallWindow(PictureView(frame: CGRect(x: 0, y: 0, width: 640, height: 360))) }


    private func smallWindow(_ view: PictureView) async throws {
        try XCTSkipUnless(PictureView.supported, "no Picture in Picture on this simulator")
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try AVAudioSession.sharedInstance().setActive(true)
        window.rootViewController!.view.addSubview(view)
        let p = VLCEngine.makePlayer()
        view.playerNow = { p }
        var changes: [Bool] = []
        view.onChange = { changes.append($0) }
        p.drawable = view
        func play(_ name: String, _ ext: String) throws {
            let media = try XCTUnwrap(VLCMedia(url: file(name, ext)))
            media.addOption(":input-repeat=20")
            p.media = media
            p.play()
        }
        try play("generated", "mkv")
        try await wait("the small window can open") { view.follow(); return view.canFloat }
        func open(_ what: String) async throws {
            let asked = Date()
            view.toggle()
            let until = asked.addingTimeInterval(20)
            while Date() < until && !view.isFloating { view.follow(); try await Task.sleep(nanoseconds: 200_000_000) }
            print("PLAYBACK", type(of: view), what, view.isFloating, "after", Date().timeIntervalSince(asked), view.state)
            XCTAssertTrue(view.isFloating, what)
        }
        try await open("open")
        guard view.isFloating else { view.detach(); VLCEngine.retire(p); return }
        view.pause()
        try await wait("paused from the window") { !p.isPlaying }
        view.play()
        try await wait("going on") { p.isPlaying }
        if view.live {   // another channel: the window stays
            try play("generated2", "ts")
            let until = Date().addingTimeInterval(3)
            while Date() < until { view.follow(); try await Task.sleep(nanoseconds: 200_000_000) }
            XCTAssertTrue(view.isFloating, "the window stays from one channel to the next")
            XCTAssertTrue(p.isPlaying)
        }
        view.toggle()
        try await wait("closed") { !view.isFloating }
        try await open("open again")
        view.detach()          // closing the player while the window is open
        var gone = false
        VLCEngine.retire(p) { gone = true }
        try await wait("let go", 6) { gone }
        XCTAssertFalse(view.isFloating)
        print("PLAYBACK", type(of: view), changes)
    }

    /// AirPlay's player: a break in the stream goes on at the same place; an address that never plays is given up.
    func testAirplayGoesOnAfterABreak() async throws {
        let player = AVPlayer()
        player.isMuted = true
        let keeper = try AirplayKeeper(player: player, url: file("generated3", "mp4"), live: false, start: 5)
        var gaveUp: String?, ended = false
        keeper.gaveUp = { gaveUp = $0 }
        keeper.ended = { ended = true }
        keeper.play()
        try await wait("playing from 5 s") { keeper.tick(); return (keeper.position ?? 0) > 6.5 }
        keeper.recover("test")
        try await wait("reopened at the same place") { keeper.tick(); return keeper.reconnections == 1 && player.timeControlStatus == .playing && keeper.position != nil }
        XCTAssertGreaterThan(keeper.position ?? 0, 5.5)
        XCTAssertLessThan(keeper.position ?? 99, 12)
        player.pause()
        try await Task.sleep(nanoseconds: 500_000_000)
        keeper.recover("test, paused")
        try await wait("reopened again") { keeper.reconnections == 2 }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(player.rate, 0, "a paused film stays paused")
        keeper.play()
        try await wait("the end", 25) { keeper.tick(); return ended }
        XCTAssertNil(gaveUp)
        keeper.stop()

        let bad = AirplayKeeper(player: AVPlayer(), url: URL(fileURLWithPath: "/nothing/here.mp4"), live: false, start: 0)
        bad.gaveUp = { gaveUp = $0 }
        bad.play()
        try await wait("given up") { bad.tick(); return gaveUp != nil }
        print("PLAYBACK airplay", gaveUp ?? "")
        XCTAssertFalse(gaveUp?.contains("nothing") ?? true)
    }

    func testAirplayFindsTheRealAddress() async throws {
        URLProtocol.registerClass(Redirecting.self)
        defer { URLProtocol.unregisterClass(Redirecting.self) }
        func real(_ s: String, live: Bool) async -> String? { await AirplayKeeper.realAddress(of: URL(string: s)!, live: live)?.absoluteString }
        let film = await real("https://redirect.test/film", live: false)
        XCTAssertEqual(film, "https://redirect.test/real.mp4")
        let channel = await real("https://redirect.test/live.m3u8", live: true)
        XCTAssertEqual(channel, "https://redirect.test/node/live.m3u8")
        let plain = await real("https://redirect.test/real.mp4", live: false)
        XCTAssertNil(plain, "no redirect: the address stays")
        let refused = await real("https://redirect.test/refused", live: false)
        XCTAssertNil(refused)
    }

    func testZappingKeepsTheNewChannel() async throws {
        let a = PlayItem(url: try file("generated2", "ts"), title: "A", number: 0, start: 0, key: "A"), b = PlayItem(url: try file("generated", "mkv"), title: "B", number: 0, start: 0, key: "B")
        let vc = PlayerViewController(items: [a, b], index: 0, live: true)
        vc.modalPresentationStyle = .fullScreen
        window.rootViewController!.present(vc, animated: false)
        try await Task.sleep(nanoseconds: 4_000_000_000)
        func text(_ v: UIView) -> [String] { ((v as? UILabel).flatMap { $0.isHidden ? nil : $0.text }.map { [$0] } ?? []) + v.subviews.flatMap(text) }
        XCTAssertFalse(text(vc.view).contains("No signal"), "\(text(vc.view))")
        // at every pace: before the picture, as it appears, and once it plays
        for pause in [300, 300, 50, 50, 700, 150, 1200, 400, 20, 900, 250, 500, 1500, 100, 600, 800] as [UInt64] {
            vc.switchTo(items: [a, b], index: 1)
            try await Task.sleep(nanoseconds: pause * 1_000_000)
            vc.switchTo(items: [a, b], index: 0)
            try await Task.sleep(nanoseconds: pause * 1_000_000)
        }
        vc.switchTo(items: [a, b], index: 1)
        try await Task.sleep(nanoseconds: 5_000_000_000)
        let seen = text(vc.view)
        print("PLAYBACK zap", seen)
        XCTAssertFalse(seen.contains("No signal"), "\(seen)")
        XCTAssertFalse(seen.contains("Loading…"), "\(seen)")
        vc.closeAndThen {}
        try await wait("the player closes") { self.window.rootViewController!.presentedViewController == nil }
    }

    private func buttonsAll(_ v: UIView) -> [UIButton] { v.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttonsAll($0) } }

    /// Split View: in a narrow window no button of the top row covers another or leaves the window.
    func testButtonsFitInNarrowWindows() async throws {
        for live in [false, true] {
            for width in [320.0, 375, 440, 560, 1000] {
                let item = PlayItem(url: try file("generated", "mkv"), title: "A long title that takes room", number: 7, start: 0, key: "n")
                let vc = PlayerViewController(items: [item], index: 0, live: live)
                vc.channelPanel = { UIViewController() }
                vc.programmePanel = { _ in UIViewController() }
                window.rootViewController = vc
                vc.view.frame = CGRect(x: 0, y: 0, width: width, height: 700)
                buttonsAll(vc.view).first { $0.accessibilityLabel == "Picture in Picture" }?.isHidden = false
                vc.view.setNeedsLayout(); vc.view.layoutIfNeeded()
                vc.view.setNeedsLayout(); vc.view.layoutIfNeeded()
                func shown(_ v: UIView) -> Bool { !v.isHidden && v.alpha > 0.1 && (v === vc.view || v.superview.map(shown) == true) }
                let all = buttonsAll(vc.view).filter(shown)
                    .map { ($0.accessibilityLabel ?? "?", $0.convert($0.bounds, to: vc.view)) }.filter { $0.1.minY < 220 }
                for (i, a) in all.enumerated() {
                    XCTAssertTrue(a.1.minX >= 0 && a.1.maxX <= width, "\(a) leaves a window of \(width)")
                    for b in all[(i + 1)...] { XCTAssertFalse(a.1.insetBy(dx: 1, dy: 1).intersects(b.1), "\(width) live \(live): \(a) covers \(b)") }
                }
                vc.closeAndThen {}
                window.rootViewController = UIViewController()
            }
        }
    }
}

/// A pretend server: no network.
private final class Redirecting: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "redirect.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let to = ["/film": "/real.mp4", "/live.m3u8": "/node/live.m3u8"][url.path]
        if let to {
            let next = URL(string: "https://redirect.test" + to)!
            let answer = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": next.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: next), redirectResponse: answer)
            return
        }
        let answer = HTTPURLResponse(url: url, statusCode: url.path == "/refused" ? 403 : 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data([0, 1]))
        client?.urlProtocolDidFinishLoading(self)
    }
}
