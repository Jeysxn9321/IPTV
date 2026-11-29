import SwiftUI
import UIKit

extension Color {
    static let page = Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255)      // #141414
    static let brand = Color(red: 0xe5 / 255, green: 0x09 / 255, blue: 0x14 / 255)     // #e50914
}

@main
struct IPTVApp: App {
    @State private var library = Library()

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
    }
}

/// Opens the VLC player full screen over whatever is on screen. The addresses it is given hold the login: never logged.
@MainActor
enum Player {
    /// Live: `items` is the row that was tapped and `index` the channel (zapping walks the row).
    /// Films and episodes: one item, with its resume start.
    static func play(items: [PlayItem], index: Int, live: Bool, library: Library) {
        guard !items.isEmpty, items.indices.contains(index), let top = topViewController(), !(top is PlayerViewController) else { return }
        let vc = PlayerViewController(items: items, index: index, live: live)
        if live {
            if let c = library.channel(items[index].key) { library.watched(c) }
            vc.onZap = { [weak library] i in
                guard let library = library, items.indices.contains(i), let c = library.channel(items[i].key) else { return }
                library.watched(c)
            }
        } else {
            vc.onProgress = { [weak library] item, position, length, ended in
                library?.record(key: item.key, position: position, length: length, ended: ended)
            }
        }
        vc.modalPresentationStyle = .fullScreen
        top.present(vc, animated: true)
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
