import SwiftUI

/// Sizes follow the container width (the iPhone Duo's outer and inner screens, an iPhone Pro Max, an iPad).
enum Layout {
    static let pad: CGFloat = 16
    static let gap: CGFloat = 12

    /// A row shows at least 3.2 posters (about one per 150 pt).
    static func posterWidth(_ width: CGFloat) -> CGFloat {
        let count = max(3.2, width / 150)
        let whole = count.rounded(.down)
        return max(100, (width - pad * 2 - gap * whole) / count)
    }

    /// Columns of a grid.
    static func columns(_ width: CGFloat, per: CGFloat, atLeast: Int) -> [GridItem] {
        let n = max(atLeast, Int(max(0, width) / per))
        return Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: n)
    }
}

extension Player {
    /// The playable items of a row of channels (the number is the channel's place in its group, as on the PC page)
    /// and where the tapped one is among them. Channels with no address are left out.
    static func playItems(_ list: [Channel], at index: Int, library: Library) -> (items: [PlayItem], start: Int)? {
        guard list.indices.contains(index), library.url(for: list[index]) != nil else { return nil }
        var items: [PlayItem] = []
        var start = 0
        for (n, c) in list.enumerated() {
            guard let url = library.url(for: c) else { continue }
            if n == index { start = items.count }
            items.append(PlayItem(url: url, title: c.name, number: library.number(of: c, fallback: n + 1), start: 0, key: c.ref,
                                  airplayURL: library.airplayURL(for: c)))
        }
        return (items, start)
    }

    /// A row of channels: zapping walks the row.
    static func playChannels(_ list: [Channel], at index: Int, library: Library) {
        guard let r = playItems(list, at: index, library: library) else { return }
        play(items: r.items, index: r.start, live: true, library: library)
    }
}

struct FavoriteButton: View {
    let channel: Channel
    @Environment(Library.self) private var library
    var body: some View {
        Button { library.toggleFavorite(channel) } label: {
            Label(library.isFavorite(channel) ? "Unfavorite" : "Favorite", systemImage: library.isFavorite(channel) ? "star.slash" : "star")
        }
    }
}

/// The channel's logo, else its name as a wordmark on a coloured tile (never blank, never initials).
struct ChannelArt: View {
    let channel: Channel
    var wordmarkSize: CGFloat = 22

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(gradient).overlay(wordmark)
            LogoImage(channel: channel)   // the playlist's logo, else the open logo set's
        }
    }

    private var wordmark: some View {
        let text = Feed.wordmark(channel.name)
        return Text(text)
            .font(.system(size: wordmarkSize, weight: .heavy)).minimumScaleFactor(0.4).lineLimit(2).multilineTextAlignment(.center)
            .foregroundStyle(.white).padding(max(2, wordmarkSize * 0.3))
    }

    private var gradient: LinearGradient {
        var h = 0
        for u in channel.name.unicodeScalars { h = (h * 31 + Int(u.value)) % 360 }   // same hue as the PC page
        let hue = Double(h) / 360
        return LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.45),
                                       Color(hue: hue, saturation: 0.5, brightness: 0.24)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: Films and series

/// The provider's categories as rows of posters, or the search results as a grid. Films play on a tap;
/// a series opens its page.
struct VodBrowser: View {
    let kind: VodKind
    let query: String
    @Environment(Library.self) private var library

    private var items: [VodItem] { kind == .movies ? library.movies : library.series }
    private var groups: [VodGroup] { kind == .movies ? library.movieRows : library.seriesRows }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ScrollView {
                if items.isEmpty {
                    if library.vodLoading.contains(kind) {
                        ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 60)
                    }
                } else if query.isEmpty {
                    rows(width)
                } else {
                    results(width)
                }
            }
        }
        .navigationDestination(for: VodItem.self) { item in SeriesView(series: item) }
        .task { await library.loadVod(kind) }
    }

    private func rows(_ width: CGFloat) -> some View {
        let posterWidth = Layout.posterWidth(width)
        return LazyVStack(alignment: .leading, spacing: 26) {
            ContinueRow(kind: kind, width: width)
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    if !group.name.isEmpty {
                        HStack(spacing: 6) {
                            Text(group.name).font(.headline)
                            Text("\(group.items.count)").foregroundStyle(.secondary).font(.subheadline)
                        }
                        .padding(.horizontal, Layout.pad)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: Layout.gap) {
                            ForEach(group.items) { item in cell(item, width: posterWidth) }
                        }
                        .padding(.horizontal, Layout.pad)
                    }
                }
            }
        }
        .padding(.vertical, 12)
    }

    private func results(_ width: CGFloat) -> some View {
        LazyVGrid(columns: Layout.columns(width - Layout.pad * 2, per: 130, atLeast: 3), spacing: 16) {
            ForEach(found) { item in cell(item, width: nil) }
        }
        .padding(Layout.pad)
    }

    @ViewBuilder
    private func cell(_ item: VodItem, width: CGFloat?) -> some View {
        if kind == .movies {
            Button { Player.playMovie(item, library: library) } label: {
                Poster(item: item, width: width, progress: library.progress("m:" + item.id))
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: item) {
                Poster(item: item, width: width, progress: nil)
            }
            .buttonStyle(.plain)
        }
    }

    /// Up to 1000 results, by name or category.
    private var found: [VodItem] {
        let q = query.lowercased()
        return Array(items.lazy.filter { $0.name.lowercased().contains(q) || $0.group.lowercased().contains(q) }.prefix(1000))
    }
}

/// A 2:3 poster; a dark tile with the name when there is no picture. A thin violet bar when left part way.
struct Poster: View {
    let item: VodItem
    var width: CGFloat? = nil
    var progress: Double? = nil

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay(
                Text(item.name)
                    .font(.system(size: 14, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(Color.white.opacity(0.85))
                    .padding(8)
            )
            .overlay(picture)
            .overlay(alignment: .bottom) {
                if let p = progress { ProgressBar(fraction: p) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .frame(width: width)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.name)
    }

    @ViewBuilder
    private var picture: some View {
        if let url = URL(string: item.icon), Feed.isWeb(item.icon) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    ZStack {
                        Color.black
                        image.resizable().scaledToFill()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
            }
        }
    }
}

/// The thin violet bar on the bottom of a poster or still.
struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.28))
                Rectangle().fill(LinearGradient(colors: [Color(hex: 0x9f8bfa), Color(hex: 0xe4d9ff)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: g.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }
        .frame(height: 3)
    }
}
