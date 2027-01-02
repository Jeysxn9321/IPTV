import SwiftUI
import UIKit

@main
struct IPTVApp: App {
    @State private var library = Library()

    init() {
        CrashReports.start()
        // pictures (logos, posters) are kept: 50 MB in memory, 300 MB on disk
        URLCache.shared = URLCache(memoryCapacity: 50 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024)
    }

    var body: some Scene {
        WindowGroup {
            Root()
                .environment(library)
                .preferredColorScheme(.dark)
        }
    }
}

struct Root: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.page.ignoresSafeArea()
            if library.source == nil {
                LoginView()
            } else {
                TVView()
            }
        }
        .task { await library.logos.start() }   // the open logo set's file list: read from the disk, downloaded once
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { library.cloud.refresh() }
            if phase == .background { library.syncNow() }
        }
    }
}

/// Everything that plays goes through the television. The addresses it is given hold the login: never logged.
@MainActor
enum Player {
    /// Live: `items` is the row that was tapped and `index` the channel (zapping walks the row).
    /// Films, episodes and replays: one item, with its resume start.
    static func play(items: [PlayItem], index: Int, live: Bool, library: Library,
                     nextProvider: (@MainActor (PlayItem) -> PlayItem?)? = nil) {
        guard items.indices.contains(index) else { return }
        if live {
            TVModel.shared.tune(items: items, index: index, library: library)
        } else {
            TVModel.shared.watch(items: items, index: index, library: library, nextProvider: nextProvider)
        }
    }

    /// A past programme of a channel that keeps a replay: the provider's own clock and the length in minutes.
    /// Opens in the film player (seekable, no zapping), titled "<channel> · <programme>".
    static func playReplay(_ channel: Channel, programme: Programme, library: Library) async {
        guard let url = await library.replayURL(for: channel, programme: programme) else { return }
        let key = "r:\(channel.ref):\(Int(programme.start.timeIntervalSince1970))"
        let item = PlayItem(url: url, title: "\(channel.name) · \(programme.title)", number: 0, start: 0, key: key)
        play(items: [item], index: 0, live: false, library: library)
    }

    static func playMovie(_ movie: VodItem, library: Library) {
        guard let url = library.url(forMovie: movie) else { return }
        let key = "m:" + movie.id
        let item = PlayItem(url: url, title: movie.name, number: 0, start: library.startPosition(key), key: key)
        play(items: [item], index: 0, live: false, library: library)
    }

    /// The item of an episode, titled "<series> · S2 E5", with the series and place kept for the "Continue" row.
    static func episodeItem(_ episode: Episode, of series: VodItem, start: Double, library: Library) -> PlayItem? {
        guard let url = library.url(forEpisode: episode) else { return nil }
        let title = String(localized: "\(series.name) · S\(episode.season) E\(episode.number)")
        return PlayItem(url: url, title: title, number: 0, start: start, key: "e:" + episode.id,
                        seriesID: series.id, seriesTitle: series.name, season: episode.season, episode: episode.number)
    }

    /// `seasons` (the series' seasons and episodes) lets the player offer the next episode when this one ends.
    static func playEpisode(_ episode: Episode, of series: VodItem,
                            seasons: [(season: Int, episodes: [Episode])] = [], library: Library) {
        let start = library.startPosition("e:" + episode.id)
        guard let item = episodeItem(episode, of: series, start: start, library: library) else { return }
        var provider: (@MainActor (PlayItem) -> PlayItem?)?
        if !seasons.isEmpty {
            provider = { [weak library] current in
                guard let library = library, current.key.hasPrefix("e:") else { return nil }
                let id = String(current.key.dropFirst(2))
                guard let next = Feed.nextEpisode(after: id, in: seasons) else { return nil }
                return Player.episodeItem(next, of: series, start: 0, library: library)
            }
        }
        play(items: [item], index: 0, live: false, library: library, nextProvider: provider)
    }

    /// Resumes an episode of the "Continue" row: finds it again in its series, then plays it.
    static func resumeEpisode(_ entry: ContinueEntry, library: Library) async {
        guard entry.isEpisode else { return }
        let id = String(entry.key.dropFirst(2))
        let seasons = await library.episodes(of: entry.item)
        for group in seasons {
            if let episode = group.episodes.first(where: { $0.id == id }) {
                playEpisode(episode, of: entry.item, seasons: seasons, library: library)
                return
            }
        }
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
