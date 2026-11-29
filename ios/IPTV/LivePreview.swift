import SwiftUI
import UIKit
import AVFoundation
import Observation
import MobileVLCKit

/// Shared flags. IPTV providers often allow only one or two connections: while the full player is open,
/// or a long-press preview is showing, the banner and the tiles do not play. Addresses are never logged.
@MainActor @Observable
final class PlayerState {
    static let shared = PlayerState()
    /// The full player is on screen.
    var isOpen = false
    /// How many long-press previews are showing (0 or 1).
    var previews = 0
}

/// A live picture of a channel, in the tile or banner it fills (aspect fit, black). It stays invisible, so the art
/// behind it shows, until frames come; if nothing plays within 12 seconds it stays invisible.
struct LivePreview: UIViewRepresentable {
    let url: URL?
    var muted: Bool = true

    final class Coordinator {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PreviewHost {
        let host = PreviewHost()
        host.configure(url: url, muted: muted)
        return host
    }

    func updateUIView(_ uiView: PreviewHost, context: Context) {
        uiView.configure(url: url, muted: muted)
    }

    static func dismantleUIView(_ uiView: PreviewHost, coordinator: Coordinator) {
        uiView.halt()
    }
}

/// The drawable of its own VLC player. Starts when it joins a window, stops when it leaves.
final class PreviewHost: UIView, VLCMediaPlayerDelegate {
    private var player: VLCMediaPlayer?
    private var url: URL?
    private var muted = true
    private var failWork: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isUserInteractionEnabled = false
        alpha = 0
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(url newURL: URL?, muted newMuted: Bool) {
        let changed: Bool = newURL != url
        url = newURL
        muted = newMuted
        applyMute()
        if changed {
            halt()
            if window != nil { begin() }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { halt() } else { begin() }
    }

    private func begin() {
        guard player == nil, window != nil, let u = url, Feed.isWeb(u.absoluteString) else { return }
        guard !PlayerState.shared.isOpen else { return }
        let p = VLCMediaPlayer()
        p.delegate = self
        p.drawable = self
        let media = VLCMedia(url: u)
        media.addOption(":network-caching=1500")
        p.media = media
        player = p
        alpha = 0
        p.play()
        applyMute()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.alpha < 0.5 else { return }
            self.halt()   // no picture in 12 seconds: stay invisible
        }
        failWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }

    /// Stops the stream on a background queue, so a stalled one never freezes the screen.
    func halt() {
        failWork?.cancel()
        failWork = nil
        alpha = 0
        guard let p = player else { return }
        player = nil
        p.delegate = nil
        DispatchQueue.global().async { p.stop() }
    }

    private func applyMute() {
        guard let p = player else { return }
        let a: VLCAudio? = p.audio
        a?.isMuted = muted
        if !muted {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
    }

    private func check() {
        guard let p = player else { return }
        switch p.state {
        case .playing:
            applyMute()
            failWork?.cancel()
            failWork = nil
            alpha = 1
        case .error:
            halt()
        default:
            break
        }
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.check() }
    }
}

/// What a long press on a channel tile shows: the live picture (with sound) and the name under it.
struct ChannelPreviewCard: View {
    let name: String
    let url: URL?
    private let state = PlayerState.shared

    var body: some View {
        VStack(spacing: 0) {
            LivePreview(url: url, muted: false)
                .frame(width: 320, height: 180)
                .background(Color.black)
            Text(name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(width: 320, height: 36, alignment: .leading)
                .background(Color.page)
        }
        .onAppear { state.previews += 1 }
        .onDisappear { state.previews = max(0, state.previews - 1) }
    }
}

/// The long-press menu of a channel tile: Favorite, Play, and a live preview.
struct ChannelMenu: ViewModifier {
    let channel: Channel
    let list: [Channel]
    let index: Int
    @Environment(Library.self) private var library

    func body(content: Content) -> some View {
        let url: URL? = library.url(for: channel)
        content.contextMenu {
            FavoriteButton(channel: channel)
            Button {
                Player.playChannels(list, at: index, library: library)
            } label: {
                Label("Play", systemImage: "play.fill")
            }
        } preview: {
            ChannelPreviewCard(name: channel.name, url: url)
        }
    }
}

extension View {
    func channelMenu(_ channel: Channel, in list: [Channel], at index: Int) -> some View {
        modifier(ChannelMenu(channel: channel, list: list, index: index))
    }
}
