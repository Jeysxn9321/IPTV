import Foundation

/// Does a live channel need the long network buffer? It starts with the short one, which makes changing channels
/// quick; two stalls within a minute, once it has started, say it needs the long one. Pure: the player feeds it.
struct LiveBuffer {
    /// Milliseconds of `:network-caching`.
    static let short = 1200, long = 3000
    private static let grace: Double = 2          // the first moments, and those after a pause, do not count
    private static let frozen: Double = 1.5       // the time not moving for longer than this is a stall
    private static let window: Double = 60

    private var since: Date?                      // watching since (nil: not yet)
    private var lastTime: Int?
    private var movedAt = Date.distantPast
    private var movingSince: Date?
    private var advanced = false                  // the time has moved: only then can it stop moving
    private var filling = false                   // VLC is buffering again
    private var stalled = false                   // one interruption counts once, however it shows
    private var stalls: [Date] = []
    private var answered = false

    var isWatching: Bool { since != nil }

    /// The channel has started.
    mutating func start(at now: Date) {
        self = LiveBuffer()
        since = now
        movedAt = now
    }

    /// VLC's buffering progress (0...1). True once, when the long buffer is needed.
    mutating func buffering(_ progress: Float, at now: Date) -> Bool {
        guard let since else { return false }
        filling = progress < 1
        guard filling, now.timeIntervalSince(since) >= Self.grace else { return false }
        return stall(at: now)
    }

    /// Twice a second: the player's time in milliseconds, and whether it should be playing.
    /// True once, when the long buffer is needed.
    mutating func tick(time: Int, playing: Bool, at now: Date) -> Bool {
        guard let since else { return false }
        guard playing else {   // a pause is not a stall
            self.since = now
            movedAt = now
            movingSince = nil
            lastTime = time
            filling = false
            stalled = false
            return false
        }
        if time != lastTime {
            if lastTime != nil { advanced = true }
            lastTime = time
            movedAt = now
            let moving = movingSince ?? now
            movingSince = moving
            // over: the time moves and VLC is done (or it has moved for 3 s, whatever VLC says)
            if stalled && (!filling || now.timeIntervalSince(moving) >= 3) { stalled = false; filling = false }
            return false
        }
        guard advanced, now.timeIntervalSince(movedAt) > Self.frozen, now.timeIntervalSince(since) >= Self.grace else { return false }
        movingSince = nil
        return stall(at: now)
    }

    private mutating func stall(at now: Date) -> Bool {
        guard !stalled else { return false }
        stalled = true
        movingSince = nil
        stalls = stalls.filter { now.timeIntervalSince($0) <= Self.window }
        stalls.append(now)
        guard stalls.count >= 2, !answered else { return false }
        answered = true
        return true
    }
}

/// The channels that proved they need the long buffer, as short hashes of their keys (a key may be an address).
enum LongBufferList {
    static let defaultsKey = "iptv.live.longbuffer"
    static let cap = 200

    /// Pure: the list with this channel as the newest, at most `cap` long.
    static func adding(_ channelKey: String, to list: [String]) -> [String] {
        let hash = SyncKeys.shortHash(channelKey)
        var out = list.filter { $0 != hash }
        out.append(hash)
        return Array(out.suffix(cap))
    }

    static func contains(_ channelKey: String, in defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: defaultsKey) ?? []).contains(SyncKeys.shortHash(channelKey))
    }

    static func add(_ channelKey: String, in defaults: UserDefaults = .standard) {
        defaults.set(adding(channelKey, to: defaults.stringArray(forKey: defaultsKey) ?? []), forKey: defaultsKey)
    }
}
