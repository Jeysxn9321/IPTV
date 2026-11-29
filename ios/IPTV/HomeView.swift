import SwiftUI

/// Sizes follow the container width (the iPhone Duo's outer and inner screens, an iPhone Pro Max, an iPad).
enum Layout {
    static let pad: CGFloat = 16
    static let gap: CGFloat = 12

    /// A row shows at least 2.2 channel tiles (about one per 230 pt), so the next one peeks in.
    static func channelTileWidth(_ width: CGFloat) -> CGFloat {
        let count = max(2.2, width / 230)
        let whole = count.rounded(.down)
        return max(150, (width - pad * 2 - gap * whole) / count)
    }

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

/// iOS 18 and later: a sidebar on the iPad and on a wide window; iOS 17 keeps the tab bar.
struct AdaptiveTabs: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.tabViewStyle(.sidebarAdaptable)
        } else {
            content
        }
    }
}

extension Player {
    /// A row of channels: the number on the tile is the place in the row, as on the PC page.
    static func playChannels(_ list: [Channel], at index: Int, library: Library) {
        guard list.indices.contains(index), library.url(for: list[index]) != nil else { return }
        var items: [PlayItem] = []
        var start = 0
        for (n, c) in list.enumerated() {
            guard let url = library.url(for: c) else { continue }
            if n == index { start = items.count }
            items.append(PlayItem(url: url, title: c.name, number: n + 1, start: 0, key: c.ref))
        }
        play(items: items, index: start, live: true, library: library)
    }
}

struct HomeView: View {
    @Environment(Library.self) private var library
    @State private var query = ""

    var body: some View {
        TabView {
            tab("Live TV", "tv") {
                if query.isEmpty { LiveRows() } else { ChannelGrid(channels: found) }
            }
            if library.isXtream {
                tab("Films", "film") { VodBrowser(kind: .movies, query: query) }
                tab("Séries", "rectangle.stack") { VodBrowser(kind: .series, query: query) }
            }
            tab("Favorites", "star") { ChannelGrid(channels: query.isEmpty ? library.favoriteChannels : found) }
            tab("Recent", "clock") { ChannelGrid(channels: query.isEmpty ? library.recentChannels : found) }
        }
        .tint(.brand)
        .modifier(AdaptiveTabs())
    }

    private func tab<C: View>(_ title: String, _ icon: String, @ViewBuilder _ content: () -> C) -> some View {
        NavigationStack {
            content()
                .background(Color.page)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
                .textInputAutocapitalization(.never)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Reload") { Task { await library.reload() } }
                            Button("Log out", role: .destructive) { library.logOut() }
                        } label: { Image(systemName: library.loading ? "arrow.triangle.2.circlepath" : "ellipsis.circle") }
                    }
                }
        }
        .tabItem { Label(title, systemImage: icon) }
    }

    /// Up to 1000 results, by name or group.
    private var found: [Channel] {
        let q = query.lowercased()
        return Array(library.channels.lazy.filter { $0.name.lowercased().contains(q) || $0.group.lowercased().contains(q) }.prefix(1000))
    }
}

// MARK: Live TV

/// The hero banner, then the playlist's groups as rows of tiles.
struct LiveRows: View {
    @Environment(Library.self) private var library

    private var hero: Channel? {
        library.recentChannels.first ?? library.groups.first?.channels.first ?? library.channels.first
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let tileWidth = Layout.channelTileWidth(width)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if let hero = hero { Hero(channel: hero, width: width) }
                    ForEach(library.groups, id: \.name) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text(group.name).font(.headline)
                                Text("\(group.channels.count)").foregroundStyle(.secondary).font(.subheadline)
                            }
                            .padding(.horizontal, Layout.pad)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: Layout.gap) {
                                    ForEach(Array(group.channels.enumerated()), id: \.element.id) { n, c in
                                        Button { Player.playChannels(group.channels, at: n, library: library) } label: {
                                            Tile(channel: c, number: n + 1, width: tileWidth)
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu { FavoriteButton(channel: c) }
                                    }
                                }
                                .padding(.horizontal, Layout.pad)
                            }
                        }
                    }
                }
                .padding(.vertical, 12)
            }
        }
    }
}

/// The last watched channel (else the first one): a big tile with its name, LIVE, Play and Favorite.
/// Wide: the tile on the left, the name and buttons on the right. Narrow: stacked.
struct Hero: View {
    let channel: Channel
    let width: CGFloat
    @Environment(Library.self) private var library

    /// The row the channel belongs to, so zapping walks it.
    private var row: (list: [Channel], index: Int) {
        if let g = library.groups.first(where: { $0.name == channel.group }),
           let i = g.channels.firstIndex(where: { $0.id == channel.id }) {
            return (g.channels, i)
        }
        return ([channel], 0)
    }

    private func play() {
        let r = row
        Player.playChannels(r.list, at: r.index, library: library)
    }

    var body: some View {
        let wide = width >= 700
        let inner = max(0, width - Layout.pad * 2)
        let artWidth = wide ? min(inner * 0.6, 420 * 16 / 9) : inner
        Group {
            if wide {
                HStack(alignment: .center, spacing: 24) {
                    art(artWidth)
                    info.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    art(artWidth)
                    info
                }
            }
        }
        .padding(.horizontal, Layout.pad)
    }

    private func art(_ w: CGFloat) -> some View {
        Button(action: play) {
            ChannelArt(channel: channel, wordmarkSize: 40, showLive: false, showStar: false)
                .frame(width: w, height: w * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 10) {
            LiveBadge(size: 11)
            Text(channel.name).font(.title2.weight(.bold)).lineLimit(2)
            HStack(spacing: 10) {
                Button(action: play) {
                    Label("Play", systemImage: "play.fill")
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 22).frame(height: 44)
                        .background(Color.brand, in: RoundedRectangle(cornerRadius: 6))
                }
                Button { library.toggleFavorite(channel) } label: {
                    Label(library.isFavorite(channel) ? "Unfavorite" : "Favorite",
                          systemImage: library.isFavorite(channel) ? "star.fill" : "star")
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 18).frame(height: 44)
                        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .buttonStyle(.plain)
        }
    }
}

struct LiveBadge: View {
    var size: CGFloat = 9
    var body: some View {
        Text("LIVE")
            .font(.system(size: size, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Color.brand, in: RoundedRectangle(cornerRadius: 3))
    }
}

/// Favorites, Recent and search results: one grid.
struct ChannelGrid: View {
    let channels: [Channel]
    @Environment(Library.self) private var library

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                LazyVGrid(columns: Layout.columns(geo.size.width - Layout.pad * 2, per: 200, atLeast: 2), spacing: 18) {
                    ForEach(Array(channels.enumerated()), id: \.element.id) { n, c in
                        Button { Player.playChannels(channels, at: n, library: library) } label: {
                            Tile(channel: c, number: n + 1, width: nil)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { FavoriteButton(channel: c) }
                    }
                }
                .padding(Layout.pad)
            }
        }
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
    var showLive = true
    var showStar = true
    @Environment(Library.self) private var library

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(gradient).overlay(wordmark)
            if let url = URL(string: channel.logo), Feed.isWeb(channel.logo) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        ZStack { Color.black.opacity(0.35); image.resizable().scaledToFit().padding(14) }
                    }
                }
            }
            if showLive { LiveBadge().padding(6) }
            if showStar && library.isFavorite(channel) {
                Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(6)
            }
        }
    }

    private var wordmark: some View {
        let text = Feed.wordmark(channel.name)
        return Text(text)
            .font(.system(size: wordmarkSize, weight: .heavy)).minimumScaleFactor(0.4).lineLimit(2).multilineTextAlignment(.center)
            .foregroundStyle(.white).padding(10)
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

/// A 16:9 tile with the channel number (grey) before its name.
struct Tile: View {
    let channel: Channel
    let number: Int
    let width: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ChannelArt(channel: channel)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 5) {
                Text("\(number)").foregroundStyle(.secondary)
                Text(channel.name).lineLimit(1)
            }
            .font(.caption)
        }
        .frame(width: width)
        .accessibilityElement(children: .combine)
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

/// A 2:3 poster; a dark tile with the name when there is no picture. A thin red bar when left part way.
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
            .clipShape(RoundedRectangle(cornerRadius: 6))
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

/// The thin red bar on the bottom of a poster or still.
struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.35))
                Rectangle().fill(Color.brand).frame(width: g.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }
        .frame(height: 3)
    }
}
