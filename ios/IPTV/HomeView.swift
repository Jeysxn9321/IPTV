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

struct HomeView: View {
    @Environment(Library.self) private var library
    @Environment(\.horizontalSizeClass) private var size
    @State private var query = ""
    @State private var settings = false

    var body: some View {
        TabView {
            tab("Live TV", "tv", filters: true) {
                if query.isEmpty { LiveRows() } else { ChannelGrid(channels: found) }
            }
            if library.isXtream {
                tab("Guide TV", "calendar", filters: true) { GuideView(query: query) }
                tab("Films", "film", filters: false) { VodBrowser(kind: .movies, query: query) }
                tab("Séries", "rectangle.stack", filters: false) { VodBrowser(kind: .series, query: query) }
            }
            if library.isXtream && size == .compact {
                // A phone has room for five tabs: Favorites and Recent share one.
                tab("My list", "star", filters: true) {
                    if query.isEmpty { MyList() } else { ChannelGrid(channels: found) }
                }
            } else {
                tab("Favorites", "star", filters: true) { ChannelGrid(channels: query.isEmpty ? library.visibleFavorites : found) }
                tab("Recent", "clock", filters: true) { ChannelGrid(channels: query.isEmpty ? library.visibleRecents : found) }
            }
        }
        .tint(.brand)
        .modifier(AdaptiveTabs())
        .sheet(isPresented: $settings) { SettingsView().environment(library) }
    }

    private func tab<C: View>(_ title: LocalizedStringKey, _ icon: String, filters: Bool, @ViewBuilder _ content: () -> C) -> some View {
        NavigationStack {
            content()
                .background(Color.page)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
                .textInputAutocapitalization(.never)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if filters { FilterMenus() }
                        Menu {
                            Button("Reload") { Task { await library.reload() } }
                            Button("Settings") { settings = true }
                            Button("Log out", role: .destructive) { library.logOut() }
                        } label: { Image(systemName: library.loading ? "arrow.triangle.2.circlepath" : "ellipsis.circle") }
                    }
                }
        }
        .tabItem { Label(title, systemImage: icon) }
    }

    /// Up to 1000 results, by name or group, inside the three filters.
    private var found: [Channel] {
        let q = query.lowercased()
        return Array(library.visibleChannels.lazy.filter { $0.name.lowercased().contains(q) || $0.group.lowercased().contains(q) }.prefix(1000))
    }
}

// MARK: Live TV

/// The hero banner, then the playlist's groups as rows of tiles. With a category picked: that group as a grid.
struct LiveRows: View {
    @Environment(Library.self) private var library

    private var hero: Channel? {
        library.recentChannels.first ?? library.visibleGroups.first?.channels.first ?? library.visibleChannels.first
    }

    var body: some View {
        if !library.filterCategory.isEmpty {
            ChannelGrid(channels: library.visibleGroups.first?.channels ?? [])
        } else {
            rows
        }
    }

    private var rows: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let tileWidth = Layout.channelTileWidth(width)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if let hero = hero { Hero(channel: hero, width: width) }
                    ForEach(library.visibleGroups, id: \.name) { group in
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
                                            Tile(channel: c, number: library.number(of: c, fallback: n + 1), width: tileWidth)
                                        }
                                        .buttonStyle(.plain)
                                        .channelMenu(c, in: group.channels, at: n)
                                    }
                                }
                                .padding(.horizontal, Layout.pad)
                            }
                        }
                        .task { await library.prefetchGuide(Array(group.channels.prefix(20))) }   // the programme under each tile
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSearching) private var searching
    @AppStorage("iptv.hero.sound") private var heroSound = false
    @State private var onScreen = false
    @State private var playing = false
    private let state = PlayerState.shared

    /// The banner plays only while its tab shows, the app is in front, no search is open and nothing else plays.
    private var allowed: Bool {
        let quiet: Bool = !state.isOpen && state.previews == 0
        return onScreen && scenePhase == .active && !searching && quiet
    }

    /// The row the channel belongs to, so zapping walks it.
    private var row: (list: [Channel], index: Int) {
        if let g = library.visibleGroups.first(where: { $0.name == channel.group }),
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
        .task(id: channel.ref) { await library.prefetchGuide([channel]) }
        .onAppear {
            state.previews = 0
            onScreen = true
        }
        .onDisappear { onScreen = false }
        .task(id: allowed) {
            guard allowed else {
                playing = false
                return
            }
            try? await Task.sleep(nanoseconds: 800_000_000)   // on screen for 0.8 s first
            if !Task.isCancelled { playing = true }
        }
    }

    private func art(_ w: CGFloat) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Button(action: play) {
                ChannelArt(channel: channel, wordmarkSize: 40, showLive: false, showStar: false)
                    .frame(width: w, height: w * 9 / 16)
                    .overlay { picture }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
            if playing { soundButton }
        }
        .frame(width: w, height: w * 9 / 16)
    }

    /// The channel live, muted unless the person turned its sound on.
    @ViewBuilder
    private var picture: some View {
        if playing {
            LivePreview(url: library.url(for: channel), muted: !heroSound)
                .allowsHitTesting(false)
        }
    }

    private var soundButton: some View {
        Button { heroSound.toggle() } label: {
            Image(systemName: heroSound ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Color.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .padding(8)
        .accessibilityLabel(heroSound ? "Sound off" : "Sound on")
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 10) {
            LiveBadge(size: 11)
            Text(channel.name).font(.title2.weight(.bold)).lineLimit(2)
            if library.isXtream { onAir }
            HStack(spacing: 10) {
                Button(action: play) {
                    Label("Play", systemImage: "play.fill")
                        .font(.headline).foregroundStyle(Color.onBrand)
                        .padding(.horizontal, 22).frame(height: 44)
                        .background(Color.brand, in: Capsule())
                }
                Button { library.toggleFavorite(channel) } label: {
                    Label(library.isFavorite(channel) ? "Unfavorite" : "Favorite",
                          systemImage: library.isFavorite(channel) ? "star.fill" : "star")
                        .font(.headline).foregroundStyle(.white)
                        .padding(.horizontal, 18).frame(height: 44)
                        .glass(Capsule())
                }
            }
            .buttonStyle(Press())
        }
    }
}

extension Hero {
    /// The programme on air: its title, its hours and a thin violet line for how far it is.
    @ViewBuilder
    fileprivate var onAir: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let p = library.now(for: channel, at: context.date)?.current {
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(p.range).font(.caption).foregroundStyle(.secondary)
                    ProgressBar(fraction: p.fraction(at: context.date))
                        .frame(maxWidth: 260)
                        .clipShape(Capsule())
                }
            }
        }
    }
}

struct LiveBadge: View {
    var size: CGFloat = 9
    var body: some View {
        Text("LIVE")
            .font(.system(size: size, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(hex: 0xd9303d), in: Capsule())
    }
}

/// Favorites, Recent and search results: one grid.
/// Favorites and Recent on one tab, picked with a segmented control.
struct MyList: View {
    @Environment(Library.self) private var library
    @AppStorage("iptv.mylist") private var showRecent = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $showRecent) {
                Text("Favorites").tag(false)
                Text("Recent").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Layout.pad)
            .padding(.top, 8)
            ChannelGrid(channels: showRecent ? library.visibleRecents : library.visibleFavorites)
        }
    }
}

struct ChannelGrid: View {
    let channels: [Channel]
    @Environment(Library.self) private var library

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                LazyVGrid(columns: Layout.columns(geo.size.width - Layout.pad * 2, per: 200, atLeast: 2), spacing: 18) {
                    ForEach(Array(channels.enumerated()), id: \.element.id) { n, c in
                        Button { Player.playChannels(channels, at: n, library: library) } label: {
                            Tile(channel: c, number: library.number(of: c, fallback: n + 1), width: nil)
                        }
                        .buttonStyle(.plain)
                        .channelMenu(c, in: channels, at: n)
                    }
                }
                .padding(Layout.pad)
            }
        }
        .task(id: channels.count) { await library.prefetchGuide(Array(channels.prefix(24))) }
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
            LogoImage(channel: channel)   // the playlist's logo, else the open logo set's
            if showLive { LiveBadge().padding(6) }
            if showStar && library.isFavorite(channel) {
                Image(systemName: "star.fill").font(.caption).foregroundStyle(Color.brand)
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
    @Environment(Library.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ChannelArt(channel: channel)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack(spacing: 5) {
                Text("\(number)").foregroundStyle(.secondary)
                Text(channel.name).lineLimit(1)
            }
            .font(.caption)
            if library.isXtream {   // the programme on air, a grey line (a blank one keeps the rows level until it is known)
                Text(library.now(for: channel)?.current?.title ?? " ")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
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
