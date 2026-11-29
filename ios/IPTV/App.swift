import SwiftUI
import UIKit

extension Color {
    static let page = Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255)      // #141414
    static let brand = Color(red: 0xe5 / 255, green: 0x09 / 255, blue: 0x14 / 255)     // #e50914
}

@main
struct IPTVApp: App {
    @State private var library = Library()

    init() {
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

    var body: some View {
        ZStack {
            Color.page.ignoresSafeArea()
            if library.source == nil {
                LoginView()
            } else {
                HomeView()
            }
        }
        .task { await library.logos.start() }   // the open logo set's file list: read from the disk, downloaded once
    }
}

/// Opens the VLC player full screen over whatever is on screen. The addresses it is given hold the login: never logged.
@MainActor
enum Player {
    /// Live: `items` is the row that was tapped and `index` the channel (zapping walks the row).
    /// Films, episodes and replays: one item, with its resume start.
    static func play(items: [PlayItem], index: Int, live: Bool, library: Library) {
        guard !items.isEmpty, items.indices.contains(index), let top = topViewController(), !(top is PlayerViewController) else { return }
        let vc = PlayerViewController(items: items, index: index, live: live)
        if live {
            if let c = library.channel(items[index].key) { library.watched(c) }
            // the zap list can change while playing (a category picked in the channel list): read it from the player
            vc.onZap = { [weak library, weak vc] i in
                guard let library = library, let vc = vc, vc.items.indices.contains(i),
                      let c = library.channel(vc.items[i].key) else { return }
                library.watched(c)
            }
            vc.channelPanel = { [weak library, weak vc] in
                guard let library = library else { return UIViewController() }
                return Player.channelPanelController(library: library, player: vc)
            }
            if library.isXtream {
                vc.nowProvider = { [weak library] item in
                    guard let library = library, let c = library.channel(item.key) else { return (nil, nil) }
                    let list = await library.guide(for: c, full: false)
                    let r = Programme.nowNext(list)
                    return (r.current, r.next)
                }
                vc.programmePanel = { [weak library, weak vc] item in
                    guard let library = library, let c = library.channel(item.key) else { return UIViewController() }
                    return Player.programmePanelController(library: library, channel: c, player: vc)
                }
            }
        } else {
            vc.onProgress = { [weak library] item, position, length, ended in
                // only films and episodes are resumed (a replay has no saved position)
                guard item.key.hasPrefix("m:") || item.key.hasPrefix("e:") else { return }
                library?.record(key: item.key, position: position, length: length, ended: ended)
            }
        }
        vc.modalPresentationStyle = .fullScreen
        top.present(vc, animated: true)
    }

    private static func channelPanelController(library: Library, player: PlayerViewController?) -> UIViewController {
        let panel = ChannelPanel(library: library, playingKey: player?.current.key ?? "",
                                 onPick: { [weak player] items, start in player?.switchTo(items: items, index: start) },
                                 onClose: { [weak player] in player?.closeOverlay() })
        let host = UIHostingController(rootView: panel)
        host.view.backgroundColor = .clear
        return host
    }

    private static func programmePanelController(library: Library, channel: Channel, player: PlayerViewController?) -> UIViewController {
        let panel = ProgrammePanel(library: library, channel: channel,
                                   onReplay: { [weak player] programme in
                                       // the live player closes, then the replay opens over the screen below it
                                       player?.closeAndThen { Task { await Player.playReplay(channel, programme: programme, library: library) } }
                                   },
                                   onClose: { [weak player] in player?.closeOverlay() })
        let host = UIHostingController(rootView: panel)
        host.view.backgroundColor = .clear
        return host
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

    static func playEpisode(_ episode: Episode, of series: VodItem, library: Library) {
        guard let url = library.url(forEpisode: episode) else { return }
        let key = "e:" + episode.id
        let item = PlayItem(url: url, title: "\(series.name) · S\(episode.season) E\(episode.number)", number: 0,
                            start: library.startPosition(key), key: key)
        play(items: [item], index: 0, live: false, library: library)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
