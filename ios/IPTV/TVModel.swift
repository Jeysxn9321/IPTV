import SwiftUI
import UIKit
import AudioToolbox

/// What the area around the picture shows.
enum TVPanel: String { case channels, guide, movies, series, search, remote, settings }

enum ChannelScope: Hashable { case all, favorites, recents, group(String) }

/// A channel number typed digit by digit.
struct DigitEntry: Equatable {
    private(set) var digits = ""

    /// Adds a digit and says how long to wait for the next one: nearly nothing once the number cannot get longer.
    mutating func press(_ digit: Int, last: Int) -> TimeInterval {
        let longest = max(1, String(last).count)
        if digits.count >= longest { digits = "" }
        digits += String(digit)
        return digits.count >= longest ? 0.24 : 1.2
    }

    mutating func take() -> Int? {
        defer { digits = "" }
        return Int(digits)
    }
}

/// The television: the one live player that never leaves the screen, what is tuned, and what is shown around it.
@MainActor @Observable
final class TVModel {
    static let shared = TVModel()
    static let effectKey = "channelEffect"
    static let clickKey = "remoteClick"

    /// What the controls read from the player; replaced only when something changed.
    struct Look: Equatable {
        var playing = false, fills = false, canFit = false, onTV = false
        var canPip = false, hasTwo = false, canSplit = false, muted = false
        var rate: Float = 1
    }

    var panel = TVPanel.channels
    var drawer = true          // the panel beside a wide picture
    var overlay = false        // the panel over a full screen picture (a phone on its side)
    var scope = ChannelScope.all
    var query = ""
    var chrome = true
    var folded = false         // half open on a table
    var tabletop = false       // the same layout, asked by hand
    var standby = false
    var pickingSecond = false
    private(set) var live: PlayerViewController?
    private(set) var film: PlayerViewController?
    private(set) var channel: Channel?
    private(set) var previous: Channel?
    private(set) var entry = DigitEntry()
    private(set) var toast: String?
    private(set) var flashing = false
    private(set) var look = Look()
    private(set) var position = 0.0
    private(set) var length = 0.0

    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var dialing: Task<Void, Never>?
    @ObservationIgnored private var toasting: Task<Void, Never>?
    @ObservationIgnored private let haptic = UIImpactFeedbackGenerator(style: .light)

    /// The player the controls act on.
    var active: PlayerViewController? { film ?? live }

    // MARK: Channels

    /// The television comes on at once, on the channel watched last.
    func start(_ library: Library) {
        self.library = library
        guard live == nil, film == nil, !standby, !library.channels.isEmpty else { return }
        let recent = library.recentChannels
        previous = recent.count > 1 ? recent[1] : nil
        guard let first = recent.first ?? library.favoriteChannels.first ?? library.visibleChannels.first ?? library.channels.first else { return }
        let before = previous
        tune(first)
        previous = before
    }

    /// One channel, among all of them (the ones the filters leave when it is one of these).
    func tune(_ c: Channel) {
        guard let library else { return }
        let shown = library.visibleChannels
        if let i = shown.firstIndex(where: { $0.ref == c.ref }) {
            tune(shown, at: i)
        } else if let i = library.channels.firstIndex(where: { $0.ref == c.ref }) {
            tune(library.channels, at: i)
        }
    }

    func tune(_ list: [Channel], at index: Int) {
        guard let library, let r = Player.playItems(list, at: index, library: library) else { return }
        tune(items: r.items, index: r.start, library: library)
    }

    func tune(items: [PlayItem], index: Int, library: Library) {
        self.library = library
        guard items.indices.contains(index) else { return }
        if film != nil { film?.leave(); film = nil }
        standby = false
        if pickingSecond, let live {
            pickingSecond = false
            live.openSecond(items: items, index: index)
            reveal()
            return
        }
        if let live {
            live.switchTo(items: items, index: index)
            return
        }
        let vc = PlayerViewController(items: items, index: index, live: true)
        connect(vc)
        vc.onZap = { [weak self, weak vc] i in
            guard let vc, vc.items.indices.contains(i) else { return }
            let key = vc.items[i].key
            DispatchQueue.main.async { self?.arrived(at: key) }
        }
        vc.onClose = { [weak self] in
            DispatchQueue.main.async { self?.live = nil; self?.standby = true }
        }
        live = vc
        arrived(at: items[index].key)
    }

    private func arrived(at key: String) {
        guard let library, let c = library.channel(key) else { return }
        library.watched(c)
        if c.ref != channel?.ref {
            if let channel { previous = channel }
            channel = c
            flash()
        }
        reveal()
    }

    func step(_ delta: Int) {
        press()
        if standby { power(); return }
        live?.step(delta)
    }

    func last() {
        press()
        if let previous { tune(previous) }
    }

    func digit(_ n: Int) {
        press()
        guard let library else { return }
        let wait = entry.press(n, last: library.lastNumber)
        dialing?.cancel()
        dialing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.dial()
        }
    }

    private func dial() {
        guard let n = entry.take(), let library else { return }
        if let c = library.channel(number: n) { tune(c) } else { say(String(localized: "Channel unavailable")) }
    }

    private func say(_ text: String) {
        toast = text
        toasting?.cancel()
        toasting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    private func flash() {
        guard UserDefaults.standard.bool(forKey: Self.effectKey), !UIAccessibility.isReduceMotionEnabled else { return }
        flashing = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            self?.flashing = false
        }
    }

    // MARK: Remote

    /// The feel of a button, and its sound when it is wanted.
    func press() {
        haptic.impactOccurred()
        if UserDefaults.standard.bool(forKey: Self.clickKey) { AudioServicesPlaySystemSound(1104) }
    }

    func mute() {
        press()
        guard let p = active else { return }
        p.setUserMuted(!p.userMuted)
        refresh()
        reveal()
    }

    func power() {
        press()
        if standby {
            standby = false
            if let live { live.resume() } else if let channel { tune(channel) } else if let library { start(library) }
            reveal()
        } else {
            film?.leave()
            film = nil
            standby = true
            live?.suspend()
        }
    }

    func open(_ p: TVPanel) {
        panel = p
        drawer = true
        overlay = true
    }

    // MARK: Films, episodes and replays

    /// Plays over the television, which waits and comes back when the film is closed.
    func watch(items: [PlayItem], index: Int, library: Library, nextProvider: (@MainActor (PlayItem) -> PlayItem?)?) {
        self.library = library
        film?.leave()
        live?.suspend()
        let vc = PlayerViewController(items: items, index: index, live: false)
        connect(vc)
        vc.nextProvider = nextProvider
        vc.onProgress = { [weak library] item, position, length, ended in
            // only films and episodes are resumed (a replay has no saved position)
            guard item.key.hasPrefix("m:") || item.key.hasPrefix("e:") else { return }
            library?.record(key: item.key, position: position, length: length, ended: ended,
                            seriesID: item.seriesID, title: item.seriesTitle ?? item.title,
                            season: item.season, episode: item.episode)
        }
        vc.onClose = { [weak self, weak vc] in
            DispatchQueue.main.async {
                guard let self, self.film === vc else { return }
                self.film = nil
                if !self.standby { self.live?.resume() }
                self.reveal()
            }
        }
        position = 0
        length = 0
        film = vc
        reveal()
    }

    // MARK: Controls over the picture

    private func connect(_ vc: PlayerViewController) {
        vc.embedded = true
        vc.onTap = { [weak self] in DispatchQueue.main.async { self?.toggleChrome() } }
        vc.onReveal = { [weak self] in DispatchQueue.main.async { self?.reveal() } }
        vc.onFold = { [weak self] on in DispatchQueue.main.async { self?.folded = on } }
        vc.onTick = { [weak self, weak vc] in
            DispatchQueue.main.async { if let self, self.active === vc { self.refresh() } }
        }
    }

    func refresh() {
        guard let p = active else { return }
        let now = Look(playing: p.playingNow, fills: p.fills, canFit: p.canFit, onTV: p.isOnTV,
                       canPip: p.canPip, hasTwo: p.hasTwo, canSplit: p.canSplit, muted: p.userMuted, rate: p.rate)
        if now != look { look = now }
        guard film != nil else { return }
        if abs(p.position - position) >= 0.4 { position = p.position }
        if p.length != length { length = p.length }
    }

    func toggleChrome() {
        if overlay { overlay = false; return }
        if chrome { chrome = false } else { reveal() }
    }

    /// Shows the controls; they leave by themselves, except while they drive the TV or a paused film.
    func reveal() {
        chrome = true
        hiding?.cancel()
        hiding = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(6.5))
                guard !Task.isCancelled, let self else { return }
                if self.look.onTV || (self.film != nil && !self.look.playing) || UIAccessibility.isVoiceOverRunning { continue }
                self.chrome = false
                return
            }
        }
    }

    /// Logged out: nothing plays on.
    func reset() {
        film?.leave()
        live?.suspend()
        live?.onClose = nil
        live?.leave()
        film = nil
        live = nil
        channel = nil
        previous = nil
        standby = false
        pickingSecond = false
        panel = .channels
        scope = .all
        query = ""
    }
}
