import SwiftUI
import UIKit
import XCTest
@testable import IPTV

/// Walks through the app on the generated provider (Tests/demo/server.py) and keeps a picture of every screen.
/// Only run by Tests/demo/shots.sh, which gives the folder in SHOTS and photographs the simulator on request.
@MainActor
final class ScreensTests: XCTestCase {
    private var out = ""
    private var window: UIWindow!
    private let tv = TVModel.shared

    private func settle(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// Twice: as the app draws itself (`-app`), and as the simulator shows it, video included.
    private func shot(_ name: String) async {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        try? image.pngData()?.write(to: URL(fileURLWithPath: "\(out)-\(name)-app.png"))
        let want = "\(out)-\(name).want"
        FileManager.default.createFile(atPath: want, contents: nil)
        for _ in 0..<60 where FileManager.default.fileExists(atPath: want) { await settle(0.25) }
    }

    private func turn(_ to: UIInterfaceOrientationMask) async {
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: to)) { print("turn:", $0) }
        await settle(3)
    }

    private func open(_ p: TVPanel, _ name: String) async {
        tv.open(p)
        await settle(3)
        await shot(name)
    }

    func testScreens() async throws {
        guard let to = ProcessInfo.processInfo.environment["SHOTS"] else { throw XCTSkip("only for the pictures") }
        out = to
        window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first)
        await settle(2)
        await shot("00-login")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = Library(directory: dir)
        let ok = await library.logIn(address: "http://127.0.0.1:8899", account: "demo", password: "demo")
        XCTAssertTrue(ok)
        func show<V: View>(_ v: V) {
            window.rootViewController = UIHostingController(rootView: v.environment(library).preferredColorScheme(.dark))
        }
        show(Root())
        await settle(3)
        await shot("01-live")
        await settle(6)
        XCTAssertEqual(tv.look.playing, true, "the channel plays")
        tv.reveal()
        await settle(0.5)
        await shot("02-controls")
        tv.step(1)
        await settle(1)
        await shot("03-zapped")
        XCTAssertEqual(tv.channel?.name, "Meridian")
        await settle(8)
        await shot("04-quiet")
        XCTAssertFalse(tv.chrome, "the controls leave by themselves")
        await open(.guide, "05-guide")
        await open(.movies, "06-films")
        await open(.series, "07-series")
        await open(.search, "08-search")
        tv.query = "aur"
        await settle(1)
        await shot("09-found")
        tv.query = ""
        await open(.settings, "10-settings")
        await open(.remote, "11-remote")
        tv.digit(1)
        await settle(0.2)
        await shot("12-digit")
        tv.digit(2)
        await settle(4)
        await shot("13-number-12")
        XCTAssertEqual(library.number(of: try XCTUnwrap(tv.channel), fallback: 0), 12)
        tv.last()
        await settle(2)
        XCTAssertEqual(tv.channel?.name, "Meridian")
        tv.power()
        await settle(2)
        await shot("14-standby")
        tv.power()
        await settle(3)
        XCTAssertTrue(tv.look.playing, "the television comes back on")

        tv.open(.channels)
        tv.overlay = false
        await turn(.landscapeRight)
        await shot("20-sideways")
        await open(.channels, "21-sideways-channels")
        await open(.guide, "22-sideways-guide")
        tv.overlay = false
        await turn(.portrait)
        tv.tabletop = true
        await settle(3)
        await shot("30-tabletop")
        tv.tabletop = false

        await library.loadVod(.movies)
        Player.playMovie(try XCTUnwrap(library.movies.first { $0.name == "Orbit" }), library: library)
        await settle(6)
        tv.reveal()
        await settle(0.5)
        await shot("40-film")
        XCTAssertTrue(tv.look.playing, "the film plays")
        tv.film?.leave()
        await settle(2)

        await library.loadVod(.series)
        let series = try XCTUnwrap(library.series.first { $0.name == "Undertow" })
        show(NavigationStack { SeriesView(series: series) })
        await settle(3)
        await shot("41-episodes")
    }
}
