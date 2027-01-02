import SwiftUI

/// The channel list over the live picture: the categories (with their counts) and the picked one's channels, on one
/// rounded dark panel. A narrow panel shows one column at a time. Picking a channel plays it, and the category becomes
/// the zap list.
@MainActor
struct ChannelPanel: View {
    let library: Library
    let playingKey: String
    let onPick: ([PlayItem], Int) -> Void
    let onClose: () -> Void

    @State private var category: String
    @State private var showChannels = false

    init(library: Library, playingKey: String, onPick: @escaping ([PlayItem], Int) -> Void, onClose: @escaping () -> Void) {
        self.library = library
        self.playingKey = playingKey
        self.onPick = onPick
        self.onClose = onClose
        let own = library.channel(playingKey)?.group
        let start = library.groups.contains(where: { $0.name == own }) ? (own ?? "") : (library.groups.first?.name ?? "")
        _category = State(initialValue: start)
    }

    private var channels: [Channel] { library.groups.first(where: { $0.name == category })?.channels ?? [] }

    var body: some View {
        GeometryReader { geo in
            let twoColumns = geo.size.width >= 480
            VStack(spacing: 0) {
                header(twoColumns: twoColumns)
                if twoColumns {
                    HStack(spacing: 0) {
                        categoryList.frame(width: max(160, geo.size.width * 0.36))
                        Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1)
                        channelList
                    }
                } else if showChannels {
                    channelList
                } else {
                    categoryList
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .foregroundStyle(Color.white)
    }

    private func header(twoColumns: Bool) -> some View {
        HStack(spacing: 10) {
            if !twoColumns && showChannels {
                Button { showChannels = false } label: {
                    Image(systemName: "chevron.left").font(.body.weight(.semibold)).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Back")
                Text(category).font(.headline).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 36, height: 36)
            }
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .buttonStyle(.plain)
    }

    private var categoryList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(library.groups, id: \.name) { g in
                    Button {
                        category = g.name
                        showChannels = true
                    } label: {
                        HStack(spacing: 8) {
                            Capsule().fill(g.name == category ? Color.brand : Color.clear).frame(width: 3, height: 22)
                            Text(g.name).lineLimit(1)
                            Spacer(minLength: 6)
                            Text("\(g.channels.count)").foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        .padding(.vertical, 9)
                        .padding(.trailing, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 10)
        }
    }

    private var channelList: some View {
        let list = channels
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { n, c in
                        row(c, at: n, in: list)
                    }
                }
                .padding(.bottom, 10)
            }
            .onAppear {
                if let playing = list.first(where: { $0.ref == playingKey }) { proxy.scrollTo(playing.id, anchor: .center) }
            }
        }
        .task(id: category) { await library.prefetchGuide(Array(channels.prefix(40))) }
    }

    private func row(_ c: Channel, at n: Int, in list: [Channel]) -> some View {
        let playing = c.ref == playingKey
        return HStack(spacing: 4) {
            Button {
                if let r = Player.playItems(list, at: n, library: library) { onPick(r.items, r.start) }
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Text("\(library.number(of: c, fallback: n + 1))")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(minWidth: 26, alignment: .trailing)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.name).font(.subheadline).lineLimit(1)
                            .foregroundStyle(playing ? Color.brand : Color.white)
                        if let p = library.now(for: c)?.current {
                            Text(p.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 7)
                .padding(.leading, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { library.toggleFavorite(c) } label: {
                Image(systemName: library.isFavorite(c) ? "star.fill" : "star")
                    .foregroundStyle(library.isFavorite(c) ? Color.brand : Color.secondary)
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(library.isFavorite(c) ? "Unfavorite" : "Favorite")
        }
    }
}

/// Previous, now and next programme of the playing channel. A past one with a replay is tappable.
struct ProgrammePanel: View {
    let library: Library
    let channel: Channel
    let onReplay: (Programme) -> Void
    let onClose: () -> Void

    @State private var list: [Programme] = []

    init(library: Library, channel: Channel, onReplay: @escaping (Programme) -> Void, onClose: @escaping () -> Void) {
        self.library = library
        self.channel = channel
        self.onReplay = onReplay
        self.onClose = onClose
    }

    var body: some View {
        let now = Date()
        let parts = Programme.nowNext(list, at: now)
        let previous = list.last(where: { $0.end <= now })
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(channel.name).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let p = previous { line(p, highlighted: false, replayable: library.canReplay(channel, p, now: now)) }
                    if let p = parts.current { line(p, highlighted: true, replayable: false) }
                    if let p = parts.next { line(p, highlighted: false, replayable: false) }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .glass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .foregroundStyle(Color.white)
        .task { list = await library.guide(for: channel, full: true) }
    }

    @ViewBuilder
    private func line(_ p: Programme, highlighted: Bool, replayable: Bool) -> some View {
        let content = HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(p.range).font(.caption).foregroundStyle(.secondary)
                Text(p.title).font(.subheadline.weight(highlighted ? .semibold : .regular))
                    .foregroundStyle(highlighted ? Color.white : Color.white.opacity(0.75))
            }
            Spacer(minLength: 0)
            if replayable { Image(systemName: "arrow.counterclockwise").foregroundStyle(Color.white) }
        }
        if replayable {
            Button { onReplay(p) } label: { content.contentShape(Rectangle()) }
                .buttonStyle(.plain)
        } else {
            content
        }
    }
}
