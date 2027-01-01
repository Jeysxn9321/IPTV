import XCTest
@testable import IPTV

final class LiveBufferTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var buffer = LiveBuffer()
    private var now = 0.0
    private var time = 0
    private var fired = 0

    override func setUp() {
        buffer = LiveBuffer()
        now = 0; time = 0; fired = 0
        buffer.start(at: t0)
    }

    /// Ticks twice a second, with the time moving or stuck.
    private func run(_ seconds: Double, moving: Bool = true, playing: Bool = true) {
        for _ in 0..<Int(seconds * 2) {
            now += 0.5
            if moving { time += 500 }
            if buffer.tick(time: time, playing: playing, at: t0.addingTimeInterval(now)) { fired += 1 }
        }
    }
    private func fill(_ progress: Float) {
        if buffer.buffering(progress, at: t0.addingTimeInterval(now)) { fired += 1 }
    }

    func testOneStallIsNotEnoughTwoWithinAMinuteAre() {
        run(10); run(4, moving: false)
        XCTAssertEqual(fired, 0)
        run(10); run(4, moving: false)
        XCTAssertEqual(fired, 1)
        run(10); run(4, moving: false)
        XCTAssertEqual(fired, 1, "only once")
    }

    func testStallsFarApartDoNotCount() {
        run(10); run(3, moving: false); run(70); run(3, moving: false)
        XCTAssertEqual(fired, 0)
    }

    func testBufferingAndAFrozenTimeAreOneStall() {
        run(10)
        fill(0.2); run(3, moving: false); fill(0.6); fill(1)
        XCTAssertEqual(fired, 0)
        run(10); fill(0)
        XCTAssertEqual(fired, 1)
    }

    func testTheStartAndAPauseDoNotCount() {
        fill(0); fill(1); run(1)
        run(10, moving: false, playing: false)
        fill(0); fill(1); run(1)
        run(10, moving: false, playing: false)
        XCTAssertEqual(fired, 0)
    }

    func testNothingBeforeTheStart() {
        var idle = LiveBuffer()
        XCTAssertFalse(idle.buffering(0, at: t0))
        XCTAssertFalse(idle.tick(time: 0, playing: true, at: t0.addingTimeInterval(10)))
    }

    func testTheListOfChannelsIsHashedAndCapped() {
        var list: [String] = []
        for n in 0..<250 { list = LongBufferList.adding("http://s.test/\(n)", to: list) }
        XCTAssertEqual(list.count, LongBufferList.cap)
        XCTAssertFalse(list.joined().contains("s.test"))
        XCTAssertEqual(list.last, SyncKeys.shortHash("http://s.test/249"))
        XCTAssertEqual(LongBufferList.adding("http://s.test/249", to: list).count, LongBufferList.cap)
    }
}
