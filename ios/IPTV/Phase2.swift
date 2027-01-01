import SwiftUI
import UIKit
import VLCKit

// MARK: addresses and the next episode

extension Feed {
    /// The address AVPlayer (AirPlay) can play: a live `.ts` address becomes its `.m3u8` form; any other one is kept.
    static func airplayURL(_ url: URL) -> URL {
        let s = url.absoluteString
        guard s.hasSuffix(".ts") else { return url }
        return URL(string: String(s.dropLast(3)) + ".m3u8") ?? url
    }

    /// The episode after `id`: the next one of its season, else the first of the next season that has episodes.
    static func nextEpisode(after id: String, in seasons: [(season: Int, episodes: [Episode])]) -> Episode? {
        let ordered: [(season: Int, episodes: [Episode])] = seasons.sorted { $0.season < $1.season }
        for (s, group) in ordered.enumerated() {
            guard let i = group.episodes.firstIndex(where: { $0.id == id }) else { continue }
            if i + 1 < group.episodes.count { return group.episodes[i + 1] }
            for later in ordered[(s + 1)...] where !later.episodes.isEmpty {
                return later.episodes[0]
            }
            return nil
        }
        return nil
    }
}

// MARK: the "Continue" row

/// Films and Séries: the items left part way, as posters with a red bar. A tap resumes.
struct ContinueRow: View {
    let kind: VodKind
    let width: CGFloat
    @Environment(Library.self) private var library

    var body: some View {
        let list: [ContinueEntry] = library.continueList(kind)
        let posterWidth: CGFloat = Layout.posterWidth(width)
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Continue").font(.headline).padding(.horizontal, Layout.pad)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Layout.gap) {
                        ForEach(list) { entry in
                            Button { open(entry) } label: { cell(entry, width: posterWidth) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, Layout.pad)
                }
            }
        }
    }

    private func cell(_ entry: ContinueEntry, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Poster(item: entry.item, width: width, progress: entry.progress)
            if entry.isEpisode {
                Text(entry.item.name).font(.caption).lineLimit(1)
                if let s = entry.season, let e = entry.episode {
                    Text("S\(s) E\(e)").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private func open(_ entry: ContinueEntry) {
        if entry.isEpisode {
            Task { await Player.resumeEpisode(entry, library: library) }
        } else {
            Player.playMovie(entry.item, library: library)
        }
    }
}

// MARK: pieces of the player

/// A ring that empties over a number of seconds (the "Next episode" countdown).
final class CountdownRing: UIView {
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        track.fillColor = UIColor.clear.cgColor
        track.lineWidth = 3
        track.strokeColor = UIColor.white.withAlphaComponent(0.25).cgColor
        arc.fillColor = UIColor.clear.cgColor
        arc.lineWidth = 3
        arc.lineCap = .round
        arc.strokeColor = UIColor(red: 0.898, green: 0.035, blue: 0.078, alpha: 1).cgColor
        arc.strokeEnd = 0
        layer.addSublayer(track)
        layer.addSublayer(arc)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius: CGFloat = max(1, min(bounds.width, bounds.height) / 2 - 2)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let start: CGFloat = -CGFloat.pi / 2
        let end: CGFloat = CGFloat.pi * 1.5
        let path = UIBezierPath(arcCenter: center, radius: radius, startAngle: start, endAngle: end, clockwise: true)
        track.path = path.cgPath
        arc.path = path.cgPath
    }

    /// Fills the ring from empty to full over `seconds`.
    func run(seconds: Double) {
        arc.removeAllAnimations()
        arc.strokeEnd = 1
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = max(0.1, seconds)
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        arc.add(animation, forKey: "run")
    }

    func stop() {
        arc.removeAllAnimations()
        arc.strokeEnd = 0
    }
}

/// The delegate of the second multiview player: it only says "the state changed" and "buffering", on the main queue.
final class PaneDelegate: NSObject, VLCMediaPlayerDelegate {
    var onChange: ((VLCMediaPlayerState) -> Void)?
    var onBuffering: ((Float) -> Void)?

    func mediaPlayerBufferingChanged(_ progress: Float) {
        DispatchQueue.main.async { [weak self] in self?.onBuffering?(progress) }
    }

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        DispatchQueue.main.async { [weak self] in self?.onChange?(newState) }
    }
}
