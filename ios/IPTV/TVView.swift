import SwiftUI
import UIKit

/// Where the picture and the panel go. The picture is never stretched: the player letterboxes inside its frame.
struct TVLayout: Equatable {
    enum Kind { case portrait, landscape, wide, tabletop }
    var kind: Kind
    var picture: CGRect
    var panel: CGRect?

    init(size: CGSize, insets: EdgeInsets, panel p: TVPanel, drawer: Bool, overlay: Bool, tabletop: Bool) {
        let w = size.width, h = size.height
        let top = insets.top, full = CGRect(origin: .zero, size: size)
        if tabletop {
            kind = .tabletop
            picture = CGRect(x: 0, y: 0, width: w, height: h / 2)
            panel = CGRect(x: 0, y: h / 2, width: w, height: h / 2)
        } else if h > w * 1.1 {
            kind = .portrait
            let tall = min(w * 9 / 16, h * 0.5)
            picture = CGRect(x: 0, y: top, width: w, height: tall)
            panel = CGRect(x: 0, y: top + tall, width: w, height: h - top - tall)
        } else if min(w, h) < 500 {
            kind = .landscape
            picture = full
            panel = nil
            guard overlay else { return }
            if p == .channels || p == .remote {
                let wide = min(360, w * 0.44) + insets.trailing
                panel = CGRect(x: w - wide, y: 0, width: wide, height: h)
            } else {
                panel = full
                picture = Self.preview(size, insets, width: w * 0.27)
            }
        } else {
            kind = .wide
            picture = full
            panel = nil
            guard drawer else { return }
            if p == .channels || p == .remote {
                let left = (w * 1.65 / 2.65).rounded()
                picture = CGRect(x: 0, y: 0, width: left, height: h)
                panel = CGRect(x: left, y: 0, width: w - left, height: h)
            } else {
                panel = full
                picture = Self.preview(size, insets, width: w * 0.34)
            }
        }
    }

    /// The picture goes on in the corner while a panel needs the whole screen.
    private static func preview(_ size: CGSize, _ insets: EdgeInsets, width: CGFloat) -> CGRect {
        let x = size.width - width - max(14, insets.trailing)
        return CGRect(x: x, y: max(12, insets.top), width: width, height: width * 9 / 16)
    }

    var isPreview: Bool { panel?.intersects(picture) == true && picture.width < (panel?.width ?? 0) }
}

/// The television fills the app: one live picture that stays alive, and the panels around it.
struct TVView: View {
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable private var tv = TVModel.shared

    var body: some View {
        GeometryReader { geo in
            let i = geo.safeAreaInsets
            let size = CGSize(width: geo.size.width + i.leading + i.trailing, height: geo.size.height + i.top + i.bottom)
            stage(TVLayout(size: size, insets: i, panel: tv.panel, drawer: tv.drawer, overlay: tv.overlay,
                           tabletop: (tv.folded || tv.tabletop) && tv.film == nil), size, i)
                .frame(width: size.width, height: size.height)
                .ignoresSafeArea()
        }
        .ignoresSafeArea(.keyboard)
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden(!tv.chrome)
        .persistentSystemOverlays(tv.chrome ? .automatic : .hidden)
        .onAppear { tv.start(library) }
        .onChange(of: library.channels.count) { tv.start(library) }
        .onDisappear { tv.reset() }
    }

    private func stage(_ l: TVLayout, _ size: CGSize, _ insets: EdgeInsets) -> some View {
        let over = l.kind == .landscape && l.panel != nil && !l.isPreview
        return ZStack(alignment: .topLeading) {
            Color.black
            if let r = l.panel {
                TVPanelView(layout: l, insets: insets)
                    .frame(width: r.width, height: r.height)
                    .background {
                        if over { Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(0.45)) }
                    }
                    .offset(x: r.minX, y: r.minY)
                    .transition(l.kind == .portrait ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                    .zIndex(over ? 2 : 0)
            }
            picture(l, insets)
                .frame(width: l.picture.width, height: l.picture.height)
                .clipShape(RoundedRectangle(cornerRadius: l.isPreview ? 14 : 0, style: .continuous))
                .overlay {
                    if l.isPreview {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.14))
                    }
                }
                .offset(x: l.picture.minX, y: l.picture.minY)
                .zIndex(1)
            if let film = tv.film {
                ZStack {
                    Color.black
                    PlayerHost(controller: film).id(ObjectIdentifier(film))
                    FilmChrome(insets: insets, narrow: size.width < 500)
                }
                .frame(width: size.width, height: size.height)
                .transition(.opacity)
                .zIndex(3)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.88), value: l)
        .animation(.easeOut(duration: 0.25), value: tv.film == nil)
    }

    @ViewBuilder
    private func picture(_ l: TVLayout, _ insets: EdgeInsets) -> some View {
        ZStack {
            Color.black
            if let live = tv.live {
                PlayerHost(controller: live).id(ObjectIdentifier(live))
            } else if library.loading {
                ProgressView().tint(.white)
            }
            if tv.flashing { Static() }
            if tv.standby {
                Color.black
                Button { tv.power() } label: {
                    Image(systemName: "power").font(.system(size: 26, weight: .light)).foregroundStyle(Color.brand)
                        .frame(width: 72, height: 72).glass(Circle())
                }
                .buttonStyle(Press())
                .accessibilityLabel("Power")
            } else if l.isPreview {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { tv.panel = .channels; tv.overlay = false }
                    .accessibilityLabel("Full screen")
                    .accessibilityAddTraits(.isButton)
            } else {
                LiveChrome(layout: l, insets: insets)
            }
            NumberEntry(top: l.kind == .portrait ? 12 : max(20, insets.top))
        }
    }
}

/// Keeps the UIKit player in the SwiftUI screen.
struct PlayerHost: UIViewControllerRepresentable {
    let controller: PlayerViewController
    func makeUIViewController(context: Context) -> PlayerViewController { controller }
    func updateUIViewController(_ vc: PlayerViewController, context: Context) {}
}

/// The snow of an old set, for a moment, when the channel changes.
private struct Static: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
            Canvas { context, size in
                let step: CGFloat = 5
                var y: CGFloat = 0
                while y < size.height {
                    var x: CGFloat = 0
                    while x < size.width {
                        let wide = CGFloat.random(in: step...step * 4)
                        context.fill(Path(CGRect(x: x, y: y, width: wide, height: step)),
                                     with: .color(Color(white: .random(in: 0.02...0.55))))
                        x += wide
                    }
                    y += step
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct NumberEntry: View {
    let top: CGFloat
    private let tv = TVModel.shared

    var body: some View {
        VStack {
            if !tv.entry.digits.isEmpty {
                Text(verbatim: tv.entry.digits)
                    .font(.system(size: 34, weight: .light)).monospacedDigit().foregroundStyle(Color.brand)
                    .padding(.horizontal, 24).padding(.vertical, 8)
                    .glass(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .accessibilityIdentifier("digits")
            } else if let text = tv.toast {
                Text(text).font(.subheadline)
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .glass(Capsule())
            }
            Spacer(minLength: 0)
        }
        .padding(.top, top)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.15), value: tv.toast)
    }
}
