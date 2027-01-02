import SwiftUI
import Observation

/// Sizes of the guide grid: 5 points a minute, as on the PC page.
private enum GridMetric {
    static let perMinute: CGFloat = 5
    static let rowHeight: CGFloat = 54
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

/// Guide TV (Xtream only): channels as rows, times as columns, a violet line for now.
/// A channel's cell tunes to it. A first tap on a programme shows it above the grid; a second one plays it:
/// live when it is on or to come, from its start when it is over and the channel keeps a replay.
struct GuideView: View {
    /// The picture, in this view's own space: the lines above the grid stand left of it.
    let beside: CGRect?
    let top: AnyView?
    @Environment(Library.self) private var library
    private let tv = TVModel.shared
    @State private var now = Date()
    @State private var span = GuideSpan(now: Date())
    @State private var wanted = 20
    @State private var scroll = GuideScroll()
    @State private var picked: Pick?

    struct Pick: Equatable {
        var ref: String
        var programme: Programme
    }

    private var rows: [Channel] { Array(library.visibleChannels.prefix(200)) }
    private var column: CGFloat { beside == nil ? 128 : 172 }
    private var contentWidth: CGFloat { column + CGFloat(span.slots) * GridMetric.slot }

    var body: some View {
        VStack(spacing: 0) {
            if let beside {
                VStack(alignment: .leading, spacing: 0) {
                    top
                    Spacer(minLength: 0)
                    details.padding(.horizontal, 18).padding(.bottom, 6)
                }
                .frame(width: max(0, beside.minX - 12), height: beside.height, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 10)
            } else {
                details.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
            }
            grid
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                now = Date()
            }
        }
    }

    // MARK: The chosen programme

    private var shown: (channel: Channel, programme: Programme?)? {
        if let picked, let c = library.channel(picked.ref) { return (c, picked.programme) }
        guard let c = tv.channel else { return nil }
        return (c, library.now(for: c, at: now)?.current)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let s = shown {
                HStack(spacing: 8) {
                    Text(verbatim: "\(library.number(of: s.channel, fallback: 0))").foregroundStyle(Color.brand).monospacedDigit()
                    Text(s.channel.name).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.footnote.weight(.medium))
                Text(s.programme?.title ?? " ")
                    .font(beside == nil ? .headline : .title3.weight(.semibold)).lineLimit(beside == nil ? 1 : 2)
                if let p = s.programme {
                    HStack(spacing: 8) {
                        Text(p.start, style: .time)
                        if p.start <= now && now < p.end {
                            ProgressLine(fraction: p.fraction(at: now)).frame(maxWidth: 120)
                        } else {
                            Text(verbatim: "–")
                        }
                        Text(p.end, style: .time)
                    }
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("details")
    }

    // MARK: The grid

    private var grid: some View {
        let list = rows
        let tracker = scroll
        return ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(Array(list.enumerated()), id: \.element.id) { n, c in
                            GuideRow(channel: c, number: library.number(of: c, fallback: n + 1), column: column, span: span, now: now, scroll: scroll,
                                     tuned: c.ref == tv.channel?.ref,
                                     picked: picked?.ref == c.ref ? picked?.programme : nil,
                                     playChannel: { picked = nil; tv.tune(list, at: n) },
                                     playProgramme: { p in tap(p, of: c, at: n, in: list) })
                                .onAppear { if n >= wanted - 6 && wanted < list.count { wanted += 20 } }
                        }
                    } header: {
                        ruler
                    }
                }
                .frame(width: contentWidth, alignment: .leading)
                .overlay(alignment: .topLeading) {
                    Rectangle().fill(Color.brand).frame(width: 1.5)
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
                let tuned = list.firstIndex { $0.ref == tv.channel?.ref } ?? 0
                wanted = max(wanted, min(list.count, tuned + 20))
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    if tuned > 2 {
                        proxy.scrollTo(list[tuned - 2].id, anchor: .topLeading)   // builds the lazy rows around it
                        try? await Task.sleep(nanoseconds: 60_000_000)
                    }
                    proxy.scrollTo("nowAnchor", anchor: .topLeading)
                }
            }
        }
        .task(id: TaskKey(wanted: wanted, count: list.count, first: list.first?.id ?? -1)) {
            await library.prefetchGuide(Array(rows.prefix(wanted)), full: true)
        }
    }

    private var nowX: CGFloat {
        column + CGFloat(now.timeIntervalSince(span.start) / 60) * GridMetric.perMinute
    }

    /// The time header: a label every 30 minutes, pinned to the top while the rows scroll.
    private var ruler: some View {
        // the grid opens with "now - 30 min" just right of the pinned channel column
        let anchorX = max(0, CGFloat(now.addingTimeInterval(-1800).timeIntervalSince(span.start) / 60) * GridMetric.perMinute)
        return ZStack(alignment: .topLeading) {
            Color.page
            HStack(spacing: 0) {
                Color.clear.frame(width: column)
                ForEach(0..<span.slots, id: \.self) { i in
                    Text(span.start.addingTimeInterval(Double(i) * 1800).formatted(date: .omitted, time: .shortened))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .padding(.leading, 6)
                        .frame(width: GridMetric.slot, alignment: .leading)
                }
            }
            .frame(height: GridMetric.headerHeight)
            Color.clear.frame(width: 1, height: 1).id("nowAnchor").padding(.leading, anchorX)
            Pinned(scroll) {
                Color.page.frame(width: column, height: GridMetric.headerHeight)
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
        let pick = Pick(ref: c.ref, programme: p)
        guard picked == pick else { picked = pick; return }
        if p.end > Date() {
            picked = nil
            tv.tune(list, at: n)
        } else if library.canReplay(c, p) {
            Task { await Player.playReplay(c, programme: p, library: library) }
        }
    }
}

/// One channel's row: its programmes laid out by time, and its number, logo and name pinned at the left.
private struct GuideRow: View {
    let channel: Channel
    let number: Int
    let column: CGFloat
    let span: GuideSpan
    let now: Date
    let scroll: GuideScroll
    let tuned: Bool
    let picked: Programme?
    let playChannel: () -> Void
    let playProgramme: (Programme) -> Void
    @Environment(Library.self) private var library

    private var width: CGFloat { column + CGFloat(span.slots) * GridMetric.slot }

    var body: some View {
        ZStack(alignment: .topLeading) {
            programmes
            Pinned(scroll) { cell }
        }
        .frame(width: width, height: GridMetric.rowHeight, alignment: .topLeading)
    }

    private var cell: some View {
        Button(action: playChannel) {
            HStack(spacing: 8) {
                Text(verbatim: "\(number)").font(.caption2).monospacedDigit()
                    .foregroundStyle(tuned ? Color.brand : Color.white.opacity(0.5))
                    .frame(minWidth: 18, alignment: .trailing)
                if column > 150 { LogoTile(channel: channel, size: 32) }
                Text(channel.name).font(.caption.weight(tuned ? .semibold : .regular)).lineLimit(2)
                    .foregroundStyle(tuned ? Color.brand : Color.white)
                Spacer(minLength: 0)
            }
            .padding(.leading, 8).padding(.trailing, 4)
            .frame(width: column, height: GridMetric.rowHeight, alignment: .leading)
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
        let x = column + CGFloat(from.timeIntervalSince(span.start) / 60) * GridMetric.perMinute
        let w = max(2, CGFloat(to.timeIntervalSince(from) / 60) * GridMetric.perMinute - 2)
        let onAir = p.start <= now && now < p.end
        let past = p.end <= now
        let replay = past && library.canReplay(channel, p, now: now)
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let done = onAir ? w * CGFloat(now.timeIntervalSince(from) / max(1, to.timeIntervalSince(from))) : 0
        return Button { playProgramme(p) } label: {
            HStack(spacing: 4) {
                if replay { Image(systemName: "arrow.counterclockwise").font(.system(size: 10)) }
                Text(p.title).font(.caption).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(width: w, height: GridMetric.rowHeight - 6, alignment: .leading)
            .background(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Color.white.opacity(onAir ? 0.11 : 0.055)
                    if onAir { Color.brand.opacity(tuned ? 0.3 : 0.14).frame(width: done) }
                }
            }
            .foregroundStyle(past && !replay ? Color.white.opacity(0.45) : Color.white)
            .clipShape(shape)
            .overlay(shape.strokeBorder(picked == p ? Color.brand : Color.white.opacity(0.05), lineWidth: picked == p ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .offset(x: x, y: 3)
    }
}
