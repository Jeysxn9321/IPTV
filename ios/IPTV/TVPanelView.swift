import SwiftUI

/// The area under or beside the picture: a row of icons, and what the chosen one shows.
struct TVPanelView: View {
    let layout: TVLayout
    let insets: EdgeInsets
    private let tv = TVModel.shared

    private var phoneSide: Bool { layout.kind == .landscape }

    var body: some View {
        if layout.kind == .tabletop {
            RemoteView(alone: true).padding(.bottom, insets.bottom).background(Color.black)
        } else if layout.isPreview && tv.panel == .guide {
            // the guide's first lines stand left of the picture, the grid runs under both
            GuideView(beside: layout.picture.offsetBy(dx: -insets.leading, dy: 0), top: AnyView(bar))
                .padding(.top, layout.picture.minY)
                .padding(.leading, insets.leading)
                .padding(.trailing, phoneSide ? insets.trailing : 0)
        } else {
            VStack(spacing: 0) {
                bar
                content
            }
            .padding(.top, layout.kind == .portrait ? 4 : max(10, insets.top))
            .padding(.leading, layout.isPreview ? insets.leading : 0)
            .padding(.trailing, layout.isPreview ? layout.panel!.width - layout.picture.minX : (layout.kind == .portrait ? 0 : insets.trailing))
        }
    }

    private var bar: some View { PanelBar(closable: layout.kind != .portrait) }

    @ViewBuilder
    private var content: some View {
        switch tv.panel {
        case .channels: ChannelList(bottom: insets.bottom)
        case .guide: GuideView(beside: nil, top: nil)
        case .movies: NavigationStack { VodBrowser(kind: .movies, query: "").background(Color.page).toolbar(.hidden, for: .navigationBar) }.id(TVPanel.movies)
        case .series: NavigationStack { VodBrowser(kind: .series, query: "").background(Color.page).toolbar(.hidden, for: .navigationBar) }.id(TVPanel.series)
        case .search: SearchPanel(bottom: insets.bottom)
        case .remote: RemoteView().padding(.bottom, max(8, insets.bottom))
        case .settings: SettingsView()
        }
    }
}

private struct PanelBar: View {
    let closable: Bool
    @Environment(Library.self) private var library
    private let tv = TVModel.shared

    var body: some View {
        HStack(spacing: 0) {
            item("Channels", "list.bullet", .channels)
            if library.isXtream {
                item("Guide TV", "calendar", .guide)
                item("Films", "film", .movies)
                item("Séries", "square.stack", .series)
            }
            item("Search", "magnifyingglass", .search)
            item("Remote", "av.remote", .remote)
            item("Settings", "gearshape", .settings)
            if closable {
                Button {
                    tv.press()
                    tv.drawer = false
                    tv.overlay = false
                    tv.pickingSecond = false
                } label: {
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: 44).frame(height: 44).contentShape(Rectangle())
                }
                .buttonStyle(Press())
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: 560)
        .accessibilityElement(children: .contain)
    }

    private func item(_ label: LocalizedStringKey, _ icon: String, _ p: TVPanel) -> some View {
        let on = tv.panel == p
        return Button {
            tv.press()
            tv.panel = p
        } label: {
            Image(systemName: icon).font(.system(size: 16, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Color.brand : Color.white.opacity(0.62))
                .frame(maxWidth: .infinity).frame(height: 44)
                .overlay(alignment: .bottom) { Capsule().fill(on ? Color.brand : Color.clear).frame(width: 16, height: 2).padding(.bottom, 4) }
                .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .accessibilityLabel(label)
        .accessibilityIdentifier("bar." + p.rawValue)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Channels

struct ChannelList: View {
    let bottom: CGFloat
    @Environment(Library.self) private var library
    private let tv = TVModel.shared

    private var list: [Channel] {
        switch tv.scope {
        case .all: return library.visibleChannels
        case .favorites: return library.visibleFavorites
        case .recents: return library.visibleRecents
        case .group(let name): return library.groups.first { $0.name == name }?.channels ?? []
        }
    }

    var body: some View {
        let list = list
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Menu { scopes } label: {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 19, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.white)
                    .frame(height: 40)
                }
                .accessibilityIdentifier("scope")
                Spacer(minLength: 0)
                if tv.pickingSecond {
                    Image(systemName: "rectangle.split.2x1").foregroundStyle(Color.brand).accessibilityLabel("Multiview")
                }
                FilterMenus()
            }
            .padding(.horizontal, 16)
            ChannelRows(list: list, bottom: bottom, empty: library.failed || library.loading ? nil : "No channels")
        }
    }

    private var title: String {
        switch tv.scope {
        case .all: return String(localized: "Channels")
        case .favorites: return String(localized: "Favorites")
        case .recents: return String(localized: "Recent")
        case .group(let name): return name
        }
    }

    @ViewBuilder
    private var scopes: some View {
        @Bindable var tv = tv
        Picker("Channels", selection: $tv.scope) {
            Text("All").tag(ChannelScope.all)
            Label("Favorites", systemImage: "heart").tag(ChannelScope.favorites)
            Label("Recent", systemImage: "clock").tag(ChannelScope.recents)
        }
        .pickerStyle(.inline).labelsHidden()
        Picker("Category", selection: $tv.scope) {
            ForEach(library.groups, id: \.name) { g in Text(g.name).tag(ChannelScope.group(g.name)) }
        }
        .pickerStyle(.inline).labelsHidden()
    }
}

/// The channels one under the other; the one on screen is lit, and in sight when the list opens.
struct ChannelRows: View {
    let list: [Channel]
    let bottom: CGFloat
    var empty: LocalizedStringKey?
    @Environment(Library.self) private var library
    private let tv = TVModel.shared

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(list.enumerated()), id: \.element.ref) { n, c in
                        ChannelRow(channel: c, number: library.number(of: c, fallback: n + 1), tuned: c.ref == tv.channel?.ref) {
                            tv.press()
                            if c.ref == tv.channel?.ref && !tv.standby && !tv.pickingSecond { tv.toggleChrome() } else { tv.tune(list, at: n) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, bottom + 10)
                if list.isEmpty {
                    if library.loading {
                        ProgressView().tint(.white).padding(.top, 50)
                    } else if let empty {
                        Text(empty).font(.subheadline).foregroundStyle(.secondary).padding(.top, 50)
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await library.reload() }
            .onAppear { if let ref = tv.channel?.ref { proxy.scrollTo(ref, anchor: .center) } }
            .onChange(of: tv.channel?.ref) { _, ref in
                if let ref { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(ref) } }
            }
        }
        .task(id: list.first?.ref) { await library.prefetchGuide(Array(list.prefix(40)), full: false) }
    }
}

struct ChannelRow: View {
    let channel: Channel
    let number: Int
    let tuned: Bool
    let action: () -> Void
    @Environment(Library.self) private var library

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            HStack(spacing: 11) {
                Text(verbatim: "\(number)").font(.system(size: 13, weight: .medium)).monospacedDigit()
                    .foregroundStyle(tuned ? Color.brand : Color.white.opacity(0.5))
                    .frame(minWidth: 28, alignment: .trailing)
                LogoTile(channel: channel)
                VStack(alignment: .leading, spacing: 3) {
                    Text(channel.name).font(.system(size: 15, weight: .medium)).lineLimit(1)
                    if let p = library.now(for: channel)?.current {
                        HStack(spacing: 8) {
                            Text(p.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Text(p.end, format: .dateTime.hour().minute()).monospacedDigit()
                        }
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        ProgressLine(fraction: p.fraction(at: Date())).scaleEffect(y: 0.66)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if library.isFavorite(channel) {
                    Image(systemName: "heart.fill").font(.system(size: 10)).foregroundStyle(Color.brand.opacity(0.8))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(minHeight: 57)
            .background {
                if tuned {
                    shape.fill(LinearGradient(colors: [Color(hex: 0x64557D, 0.61), Color(hex: 0x3C324F, 0.62)], startPoint: .leading, endPoint: .trailing))
                        .overlay(shape.strokeBorder(Color(hex: 0xC5B4FA, 0.35)))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(Press(scale: 0.98))
        .contextMenu { FavoriteButton(channel: channel) }
        .task(id: channel.ref) { _ = await library.guide(for: channel, full: false) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(tuned ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("row\(number)")
    }
}

/// The channel's logo in a small tile, or its name when it has none.
struct LogoTile: View {
    let channel: Channel
    var size: CGFloat = 33

    var body: some View {
        ChannelArt(channel: channel, wordmarkSize: 9)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: Search

struct SearchPanel: View {
    let bottom: CGFloat
    @Environment(Library.self) private var library
    @Bindable private var tv = TVModel.shared
    @State private var kind = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $tv.query)
                    .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                    .accessibilityIdentifier("searchField")
                if !tv.query.isEmpty {
                    Button { tv.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel("Cancel")
                }
            }
            .padding(.horizontal, 14).frame(height: 44)
            .glass(Capsule())
            if library.isXtream {
                Picker("Search", selection: $kind) {
                    Text("Channels").tag(0)
                    Text("Films").tag(1)
                    Text("Séries").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if !tv.query.isEmpty {
                switch kind {
                case 1: NavigationStack { VodBrowser(kind: .movies, query: tv.query).background(Color.page).toolbar(.hidden, for: .navigationBar) }.id(1)
                case 2: NavigationStack { VodBrowser(kind: .series, query: tv.query).background(Color.page).toolbar(.hidden, for: .navigationBar) }.id(2)
                default: ChannelRows(list: found, bottom: bottom, empty: "No channels").padding(.horizontal, -16)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.top, 6)
        .onAppear { if tv.query.isEmpty { focused = true } }
    }

    private var found: [Channel] {
        let q = tv.query.lowercased()
        return Array(library.visibleChannels.lazy.filter { $0.name.lowercased().contains(q) || $0.group.lowercased().contains(q) }.prefix(1000))
    }
}
