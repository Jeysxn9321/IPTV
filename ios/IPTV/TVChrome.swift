import SwiftUI
import UIKit

/// A small round control of the glass capsule.
struct CapsuleButton: View {
    let label: LocalizedStringKey
    let icon: String
    var on = false
    var width: CGFloat = 38
    let action: () -> Void

    var body: some View {
        Button(action: action) { CapsuleIcon(icon: icon, on: on, width: width) }
            .buttonStyle(Press())
            .accessibilityLabel(label)
    }
}

struct CapsuleIcon: View {
    let icon: String
    var on = false
    var width: CGFloat = 38

    var body: some View {
        Image(systemName: icon).font(.system(size: 15, weight: .medium))
            .foregroundStyle(on ? Color.brand : Color.white.opacity(0.9))
            .frame(width: width, height: 42)
            .contentShape(Rectangle())
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1, height: 20).padding(.horizontal, 4) }
}

/// Over the live picture: the capsule, and the channel's line at the bottom. What is empty lets the touches through.
struct LiveChrome: View {
    let layout: TVLayout
    let insets: EdgeInsets
    @Environment(Library.self) private var library
    private let tv = TVModel.shared

    private var narrow: Bool { layout.picture.width < 500 }

    var body: some View {
        let edges = layout.kind == .landscape || layout.kind == .wide
        VStack(spacing: 0) {
            if tv.chrome {
                if layout.kind != .tabletop {
                    capsule.transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                ChannelLine(narrow: narrow).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.top, edges ? max(14, insets.top) : 8)
        .padding(.bottom, edges ? max(16, insets.bottom) : 8)
        .padding(.leading, edges ? max(19, insets.leading) : 10)
        .padding(.trailing, edges && layout.panel == nil ? max(19, insets.trailing) : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.35, dampingFraction: 0.9), value: tv.chrome)
    }

    private var capsule: some View {
        HStack(spacing: 0) {
            CapsuleButton(label: "Previous channel", icon: "chevron.down") { tv.step(-1) }
            CapsuleButton(label: "Next channel", icon: "chevron.up") { tv.step(1) }
            Hairline()
            CapsuleButton(label: "Last channel", icon: "arrow.uturn.backward") { tv.last() }
                .disabled(tv.previous == nil)
            if layout.kind != .portrait {
                if library.isXtream {
                    CapsuleButton(label: "Guide TV", icon: "calendar") { tv.open(.guide) }
                }
                CapsuleButton(label: "Channels", icon: "list.bullet", on: layout.panel != nil) { toggleList() }
            }
            if let c = tv.channel {
                let on = library.isFavorite(c)
                CapsuleButton(label: on ? "Unfavorite" : "Favorite", icon: on ? "heart.fill" : "heart", on: on) {
                    tv.press()
                    library.toggleFavorite(c)
                }
            }
            Hairline()
            CapsuleButton(label: tv.look.muted ? "Sound on" : "Sound off",
                          icon: tv.look.muted ? "speaker.slash.fill" : "speaker.wave.2", on: tv.look.muted) { tv.mute() }
            MoreMenu(tabletop: min(layout.picture.width, layout.picture.height) > 300 && layout.kind != .landscape)
            if layout.kind != .wide || layout.panel != nil {
                CapsuleButton(label: "Full screen",
                              icon: layout.kind == .landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                    fullScreen()
                }
            }
        }
        .padding(.horizontal, 8)
        .glass(Capsule())
        .accessibilityElement(children: .contain)
    }

    private func toggleList() {
        tv.press()
        let open = layout.panel != nil
        tv.panel = .channels
        tv.drawer = !open
        tv.overlay = !open
    }

    private func fullScreen() {
        tv.press()
        if layout.kind == .wide || UIDevice.current.userInterfaceIdiom == .pad {
            tv.drawer = false
            guard layout.kind == .portrait else { return }
        }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        tv.overlay = false
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: layout.kind == .landscape ? .portrait : .landscapeRight))
    }
}

/// What is used less often than the capsule's own buttons.
private struct MoreMenu: View {
    let tabletop: Bool
    private let tv = TVModel.shared

    var body: some View {
        Menu {
            if let p = tv.active {
                TrackMenus(player: p)
                if tv.look.canFit {
                    Button { p.toggleFit(); tv.refresh() } label: {
                        Label(tv.look.fills ? "Fit full image" : "Fill screen", systemImage: "aspectratio")
                    }
                }
                if p.hasPip {
                    Button { p.togglePip() } label: { Label("Picture in Picture", systemImage: "pip.enter") }
                        .disabled(!tv.look.canPip)
                }
                Button { p.openTV() } label: { Label("Play on TV", systemImage: "airplayvideo") }
                if tv.look.hasTwo {
                    Button { p.closeSecond(); tv.refresh() } label: { Label("Close second channel", systemImage: "rectangle") }
                } else if tv.look.canSplit {
                    Button { tv.pickingSecond = true; tv.open(.channels) } label: {
                        Label("Multiview", systemImage: "rectangle.split.2x1")
                    }
                }
            }
            if tabletop {
                Button { tv.tabletop = true } label: { Label("Tabletop mode", systemImage: "laptopcomputer") }
            }
            Button { tv.power() } label: { Label("Power", systemImage: "power") }
        } label: {
            CapsuleIcon(icon: "ellipsis")
        }
        .accessibilityLabel("More")
    }
}

struct TrackMenus: View {
    let player: PlayerViewController

    var body: some View {
        let audio = player.audioTracks, subtitles = player.subtitleTracks
        if audio.count > 1 {
            Menu {
                ForEach(audio, id: \.id) { t in
                    Button { player.pickAudio(t.id) } label: { title(t) }
                }
            } label: { Label("Audio tracks", systemImage: "waveform") }
        }
        if !subtitles.isEmpty {
            Menu {
                ForEach(subtitles, id: \.id) { t in
                    Button { player.pickSubtitle(t.id) } label: { title(t) }
                }
            } label: { Label("Subtitles", systemImage: "captions.bubble") }
        }
    }

    @ViewBuilder
    private func title(_ t: PlayerViewController.Track) -> some View {
        if t.on { Label(t.name, systemImage: "checkmark") } else { Text(t.name) }
    }
}

/// Number and name, then what is on, how far it is, and that it is live.
private struct ChannelLine: View {
    let narrow: Bool
    @Environment(Library.self) private var library
    private let tv = TVModel.shared

    var body: some View {
        if let c = tv.channel {
            TimelineView(.periodic(from: .now, by: 20)) { time in
                let p = library.now(for: c, at: time.date)?.current
                HStack(spacing: narrow ? 10 : 16) {
                    HStack(spacing: 9) {
                        Text(verbatim: "\(library.number(of: c, fallback: 1))")
                            .font(.system(size: 19, weight: .semibold)).monospacedDigit().foregroundStyle(Color.brand)
                        Text(c.name).font(.system(size: narrow ? 14 : 15, weight: .semibold)).lineLimit(1)
                    }
                    .layoutPriority(p == nil ? 1 : 0)
                    .frame(maxWidth: p == nil ? .infinity : (narrow ? 130 : 230), alignment: .leading)
                    .fixedSize(horizontal: p != nil && !narrow, vertical: false)
                    if let p {
                        Hairline()
                        VStack(alignment: .leading, spacing: 5) {
                            Text(p.title).font(.system(size: 13)).lineLimit(1)
                            HStack(spacing: 8) {
                                Text(p.start, format: .dateTime.hour().minute())
                                ProgressLine(fraction: p.fraction(at: time.date))
                                Text(p.end, format: .dateTime.hour().minute())
                            }
                            .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 5) {
                        Circle().fill(Color.live).frame(width: 6, height: 6)
                        Text("LIVE").font(.system(size: 10, weight: .bold)).tracking(0.8)
                    }
                    .fixedSize()
                }
                .padding(.horizontal, narrow ? 13 : 18)
                .frame(height: 54)
                .frame(maxWidth: 820)
                .glass(RoundedRectangle(cornerRadius: 15, style: .continuous))
            }
            .task(id: c.ref) { _ = await library.guide(for: c, full: false) }
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("osd")
        }
    }
}

struct ProgressLine: View {
    let fraction: Double
    var body: some View {
        Capsule().fill(Color.white.opacity(0.16))
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    Capsule().fill(LinearGradient(colors: [Color(hex: 0x9F8BFA), Color(hex: 0xE4D9FF)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: g.size.width * min(1, max(0, fraction)))
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
    }
}

// MARK: Films, episodes and replays

struct FilmChrome: View {
    let insets: EdgeInsets
    let narrow: Bool
    private let tv = TVModel.shared

    var body: some View {
        VStack(spacing: 0) {
            if tv.chrome, let p = tv.film {
                capsule(p).transition(.move(edge: .top).combined(with: .opacity))
                Spacer(minLength: 0)
                FilmLine(player: p).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.top, max(14, insets.top))
        .padding(.bottom, max(16, insets.bottom))
        .padding(.leading, max(narrow ? 10 : 19, insets.leading))
        .padding(.trailing, max(narrow ? 10 : 19, insets.trailing))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.35, dampingFraction: 0.9), value: tv.chrome)
    }

    private func capsule(_ p: PlayerViewController) -> some View {
        HStack(spacing: 0) {
            CapsuleButton(label: "Close", icon: "xmark") { p.leave() }
            Hairline()
            CapsuleButton(label: "Back 10 seconds", icon: "gobackward.10") { p.jump(-10); tv.reveal() }
            CapsuleButton(label: "Play or pause", icon: tv.look.playing ? "pause.fill" : "play.fill") { p.togglePlay(); tv.reveal() }
            CapsuleButton(label: "Forward 10 seconds", icon: "goforward.10") { p.jump(10); tv.reveal() }
            Hairline()
            Button { p.nextSpeed(); tv.refresh(); tv.reveal() } label: {
                Text(verbatim: "\(tv.look.rate.formatted())×").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .frame(width: 42, height: 42)
            }
            .buttonStyle(Press())
            .accessibilityLabel("Playback speed")
            CapsuleButton(label: tv.look.muted ? "Sound on" : "Sound off",
                          icon: tv.look.muted ? "speaker.slash.fill" : "speaker.wave.2", on: tv.look.muted) { tv.mute() }
            Menu {
                TrackMenus(player: p)
                if tv.look.canFit {
                    Button { p.toggleFit(); tv.refresh() } label: {
                        Label(tv.look.fills ? "Fit full image" : "Fill screen", systemImage: "aspectratio")
                    }
                }
                if p.hasPip {
                    Button { p.togglePip() } label: { Label("Picture in Picture", systemImage: "pip.enter") }
                        .disabled(!tv.look.canPip)
                }
                Button { p.openTV() } label: { Label("Play on TV", systemImage: "airplayvideo") }
            } label: { CapsuleIcon(icon: "ellipsis") }
            .accessibilityLabel("More")
        }
        .padding(.horizontal, 8)
        .glass(Capsule())
    }
}

private struct FilmLine: View {
    let player: PlayerViewController
    @State private var dragged: Double?
    private let tv = TVModel.shared

    var body: some View {
        let fraction = dragged ?? (tv.length > 0 ? tv.position / tv.length : 0)
        VStack(alignment: .leading, spacing: 4) {
            if player.items.indices.contains(player.index) {
                Text(player.items[player.index].title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }
            HStack(spacing: 10) {
                Text(verbatim: clock(fraction * tv.length))
                GeometryReader { g in
                    ProgressLine(fraction: fraction)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                dragged = min(1, max(0, v.location.x / max(1, g.size.width)))
                                tv.reveal()
                            }
                            .onEnded { _ in
                                if let dragged, tv.length > 0 { player.seek(to: dragged) }
                                dragged = nil
                            })
                }
                .frame(height: 28)
                .accessibilityElement()
                .accessibilityLabel("Playback progress")
                .accessibilityValue(Text(verbatim: clock(fraction * tv.length)))
                .accessibilityAdjustableAction { player.jump($0 == .increment ? 10 : -10) }
                Text(verbatim: clock(tv.length))
            }
            .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 4)
        .frame(maxWidth: 820)
        .glass(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
