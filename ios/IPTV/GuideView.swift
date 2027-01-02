import SwiftUI
import Observation

/// Sizes of the guide grid, as on the PC page: 5 points a minute, a 120 wide channel column.
private enum GridMetric {
    static let channelWidth: CGFloat = 120
    static let perMinute: CGFloat = 5
    static let rowHeight: CGFloat = 46
    static let headerHeight: CGFloat = 30
    static let slot: CGFloat = 30 * 5      // 30 minutes
}

/// The part of the day the grid shows: from the half hour before (now - 1 h) to the end of the day, at least 6 h ahead.
struct GuideSpan: Equatable {
    var start: Date
    var end: Date

    init(now: Date) {
        let t = now.timeIntervalSince1970
        start = Date(timeIntervalSince1970: ((t - 3600) / 1800).rounded(.down) * 1800)
        let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        let last = max(midnight.timeIntervalSince1970, t + 6 * 3600)
        end = Date(timeIntervalSince1970: (last / 1800).rounded(.up) * 1800)
    }

    var slots: Int { max(1, Int((end.timeIntervalSince(start) / 1800).rounded())) }
}

/// The horizontal scroll offset of the grid. Only the pinned channel cells read it, so a scroll redraws just those.
@MainActor @Observable
final class GuideScroll {
    var x: CGFloat = 0
}

private struct GuideOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct TaskKey: Hashable {
    var wanted: Int
    var count: Int
    var first: Int
}

/// Keeps its content at the left edge of the grid while the programmes scroll under it.
private struct Pinned<Content: View>: View {
    let scroll: GuideScroll
    let content: Content

    init(_ scroll: GuideScroll, @ViewBuilder content: () -> Content) {
        self.scroll = scroll
        self.content = content()
    }

    var body: some View { content.offset(x: scroll.x) }
}

/// Guide TV (Xtream only): channels as rows, times as columns, a violet line for now, the current programme lighter.
/// A tap on a channel, or on a programme that is on or to come, plays the channel live (the rows are the zap list);
/// a tap on a past programme of a channel that keeps a replay plays it from its start.
struct GuideView: View {
    let query: String
    @Environment(Library.self) private var library
    @State private var now = Date()
    @State private var span = GuideSpan(now: Date())
    @State private var wanted = 20
    @State private var scroll = GuideScroll()

    init(query: String) { self.query = query }

    private var rows: [Channel] {
        var list = library.visibleChannels
        if !query.isEmpty {
            let q = query.lowercased()
            list = list.filter { $0.name.lowercased().contains(q) || $0.group.lowercased().contains(q) }
        }
        return Array(list.prefix(200))
    }

    private var contentWidth: CGFloat { GridMetric.channelWidth + CGFloat(span.slots) * GridMetric.slot }

    var body: some View {
        let list = rows
        let tracker = scroll
        ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(Array(list.enumerated()), id: \.element.id) { n, c in
                            GuideRow(channel: c, number: library.number(of: c, fallback: n + 1), span: span, now: now, scroll: scroll,
                                     playChannel: { Player.playChannels(list, at: n, library: library) },
                                     playProgramme: { p in tap(p, of: c, at: n, in: list) })
                                .onAppear { if n >= wanted - 6 && wanted < list.count { wanted += 20 } }
                        }
                    } header: {
                        ruler
                    }
                }
                .frame(width: contentWidth, alignment: .leading)
                .overlay(alignment: .topLeading) {
                    Rectangle().fill(Color.brand).frame(width: 2)
                        .padding(.leading, nowX)
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(.named("guideScroll"))
            .onPreferenceChange(GuideOffsetKey.self) { value in
                MainActor.assumeIsolated { tracker.x = max(0, value) }   // preference changes arrive on the main thread
            }
            .onAppear {
                now = Date()
                span = GuideSpan(now: now)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    proxy.scrollTo("nowAnchor", anchor: .topLeading)
                }
            }
        }
        .background(Color.page)
        .task(id: TaskKey(wanted: wanted, count: list.count, first: list.first?.id ?? -1)) {
            await library.prefetchGuide(Array(rows.prefix(wanted)), full: true)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                now = Date()
            }
        }
    }

    private var nowX: CGFloat {
        GridMetric.channelWidth + CGFloat(now.timeIntervalSince(span.start) / 60) * GridMetric.perMinute
    }

    /// The time header: a label every 30 minutes, pinned to the top while the rows scroll.
    private var ruler: some View {
        // the grid opens with "now - 30 min" just right of the pinned channel column
        let anchorX = max(0, CGFloat(now.addingTimeInterval(-1800).timeIntervalSince(span.start) / 60) * GridMetric.perMinute)
        return ZStack(alignment: .topLeading) {
            Color.page
            HStack(spacing: 0) {
                Color.clear.frame(width: GridMetric.channelWidth)
                ForEach(0..<span.slots, id: \.self) { i in
                    Text(span.start.addingTimeInterval(Double(i) * 1800).formatted(date: .omitted, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.leading, 6)
                        .frame(width: GridMetric.slot, alignment: .leading)
                }
            }
            .frame(height: GridMetric.headerHeight)
            Color.clear.frame(width: 1, height: 1).id("nowAnchor").padding(.leading, anchorX)
            Pinned(scroll) {
                Color.page.frame(width: GridMetric.channelWidth, height: GridMetric.headerHeight)
            }
        }
        .frame(height: GridMetric.headerHeight)
        .background(
            GeometryReader { g in
                Color.clear.preference(key: GuideOffsetKey.self, value: -g.frame(in: .named("guideScroll")).minX)
            }
        )
    }

    private func tap(_ p: Programme, of c: Channel, at n: Int, in list: [Channel]) {
        if p.end > Date() {
            Player.playChannels(list, at: n, library: library)
        } else if library.canReplay(c, p) {
            Task { await Player.playReplay(c, programme: p, library: library) }
        }
    }
}

/// One channel's row: its programmes laid out by time, and its number and name pinned at the left.
private struct GuideRow: View {
    let channel: Channel
    let number: Int
    let span: GuideSpan
    let now: Date
    let scroll: GuideScroll
    let playChannel: () -> Void
    let playProgramme: (Programme) -> Void
    @Environment(Library.self) private var library

    private var width: CGFloat { GridMetric.channelWidth + CGFloat(span.slots) * GridMetric.slot }

    var body: some View {
        ZStack(alignment: .topLeading) {
            programmes
            Pinned(scroll) { cell }
        }
        .frame(width: width, height: GridMetric.rowHeight, alignment: .topLeading)
    }

    private var cell: some View {
        Button(action: playChannel) {
            HStack(spacing: 6) {
                Text("\(number)").font(.caption2).foregroundStyle(.secondary)
                    .frame(minWidth: 20, alignment: .trailing)
                Text(channel.name).font(.caption).lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(width: GridMetric.channelWidth, height: GridMetric.rowHeight, alignment: .leading)
            .background(Color.page)
        }
        .buttonStyle(.plain)
    }

    private var programmes: some View {
        let all = library.cachedGuide(for: channel)
        let shown = all.filter { $0.end > span.start && $0.start < span.end }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, p in block(p) }
        }
        .frame(width: width, height: GridMetric.rowHeight, alignment: .topLeading)
    }

    private func block(_ p: Programme) -> some View {
        let from = max(p.start, span.start)
        let to = min(p.end, span.end)
        let x = GridMetric.channelWidth + CGFloat(from.timeIntervalSince(span.start) / 60) * GridMetric.perMinute
        let w = max(2, CGFloat(to.timeIntervalSince(from) / 60) * GridMetric.perMinute - 2)
        let onAir = p.start <= now && now < p.end
        let past = p.end <= now
        let replay = past && library.canReplay(channel, p, now: now)
        return Button { playProgramme(p) } label: {
            HStack(spacing: 4) {
                if replay { Image(systemName: "arrow.counterclockwise").font(.system(size: 10)) }
                Text(p.title).font(.caption).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(width: w, height: GridMetric.rowHeight - 6, alignment: .leading)
            .background(onAir ? Color.brand.opacity(0.26) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .foregroundStyle(past && !replay ? Color.white.opacity(0.55) : Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .offset(x: x, y: 3)
    }
}
