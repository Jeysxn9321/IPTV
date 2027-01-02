import SwiftUI
import MediaPlayer

/// The remote: under the picture on a half-open iPhone, or in the panel.
struct RemoteView: View {
    var alone = false          // tabletop: nothing else is under the picture
    private let tv = TVModel.shared

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            Group {
                if w > h * 1.25 && w > 560 {
                    let d = min(h * 0.78, w * 0.3, 250)
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        aux(vertical: true)
                        Spacer(minLength: 0)
                        Dial(size: d)
                        Spacer(minLength: 0)
                        rockers(height: d * 0.86)
                        Spacer(minLength: 0)
                        Keypad(key: min(58, (h - 50) / 4.6))
                        Spacer(minLength: 0)
                    }
                } else if h < 330 {
                    HStack(spacing: 18) {
                        Dial(size: min(h * 0.8, w * 0.46))
                        Keypad(key: min(50, (h - 40) / 4.6, (w * 0.5 - 30) / 3.4))
                    }
                } else {
                    let d = min(w * 0.5, h * 0.36, 230)
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        aux(vertical: false)
                        Spacer(minLength: 0)
                        HStack(spacing: w * 0.06) {
                            rocker(volume: true, height: d * 0.84)
                            Dial(size: d)
                            rocker(volume: false, height: d * 0.84)
                        }
                        Spacer(minLength: 0)
                        Keypad(key: min(58, h * 0.1), wide: min(104, (w - 90) / 3))
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(width: w, height: h)
        }
        .background(SystemVolume().frame(width: 1, height: 1).opacity(0.02).accessibilityHidden(true))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func aux(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 26))
        layout {
            round("Power", "power", on: !tv.standby) { tv.power() }
            round("Guide TV", "calendar") {
                tv.press()
                tv.tabletop = false
                tv.open(.guide)
            }
            round("Last channel", "arrow.uturn.backward") { tv.last() }
            round(tv.look.muted ? "Sound on" : "Sound off", tv.look.muted ? "speaker.slash.fill" : "speaker.wave.2", on: tv.look.muted) { tv.mute() }
            if alone && tv.tabletop {
                round("Close", "xmark") { tv.tabletop = false }
            }
        }
    }

    private func round(_ label: LocalizedStringKey, _ icon: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .foregroundStyle(on ? Color.brand : Color.white.opacity(0.9))
                .frame(width: 44, height: 44).background(Key.face, in: Circle()).overlay(Circle().strokeBorder(Key.edge))
        }
        .buttonStyle(Press(scale: 0.9))
        .accessibilityLabel(label)
    }

    private func rockers(height: CGFloat) -> some View {
        HStack(spacing: 16) {
            rocker(volume: true, height: height)
            rocker(volume: false, height: height)
        }
    }

    private func rocker(volume: Bool, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            Button { volume ? change(0.0625) : tv.step(1) } label: {
                Image(systemName: volume ? "plus" : "chevron.up").frame(width: 52, height: height * 0.38).contentShape(Rectangle())
            }
            .accessibilityLabel(volume ? "Volume up" : "Next channel")
            Image(systemName: volume ? "speaker.wave.2" : "tv").font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(height: height * 0.24).accessibilityHidden(true)
            Button { volume ? change(-0.0625) : tv.step(-1) } label: {
                Image(systemName: volume ? "minus" : "chevron.down").frame(width: 52, height: height * 0.38).contentShape(Rectangle())
            }
            .accessibilityLabel(volume ? "Volume down" : "Previous channel")
        }
        .font(.system(size: 17, weight: .medium))
        .buttonStyle(Press(scale: 0.88))
        .background(Key.face, in: Capsule())
        .overlay(Capsule().strokeBorder(Key.edge))
    }

    private func change(_ delta: Float) {
        tv.press()
        SystemVolume.change(delta)
    }
}

/// How the remote's keys catch the light.
private enum Key {
    static let face = LinearGradient(colors: [Color(hex: 0x2B2A33), Color(hex: 0x131318)], startPoint: .top, endPoint: .bottom)
    static let edge = LinearGradient(colors: [Color.white.opacity(0.26), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom)
}

private struct Dial: View {
    let size: CGFloat
    private let tv = TVModel.shared

    var body: some View {
        ZStack {
            Circle().fill(Key.face)
                .overlay(Circle().strokeBorder(Key.edge, lineWidth: 1.5))
                .shadow(color: Color.brand.opacity(0.22), radius: size * 0.1)
            arrow("Next channel", "chevron.up", x: 0, y: -1) { tv.step(1) }
            arrow("Previous channel", "chevron.down", x: 0, y: 1) { tv.step(-1) }
            arrow("Last channel", "chevron.left", x: -1, y: 0) { tv.last() }
            arrow("Channels", "chevron.right", x: 1, y: 0) {
                tv.press()
                tv.tabletop = false
                tv.open(.channels)
            }
            Button { tv.press(); tv.toggleChrome() } label: {
                Text("OK").font(.system(size: size * 0.085, weight: .semibold)).tracking(1)
                    .frame(width: size * 0.42, height: size * 0.42)
                    .background(Key.face, in: Circle())
                    .overlay(Circle().strokeBorder(Color.brand.opacity(0.75), lineWidth: 1.5))
            }
            .buttonStyle(Press(scale: 0.93))
        }
        .frame(width: size, height: size)
    }

    private func arrow(_ label: LocalizedStringKey, _ icon: String, x: CGFloat, y: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size * 0.085, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                .frame(width: size * (x == 0 ? 0.5 : 0.28), height: size * (x == 0 ? 0.28 : 0.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(Press(scale: 0.85))
        .accessibilityLabel(label)
        .offset(x: x * size * 0.355, y: y * size * 0.355)
    }
}

private struct Keypad: View {
    let key: CGFloat
    var wide: CGFloat?
    private let tv = TVModel.shared

    var body: some View {
        VStack(spacing: key * 0.16) {
            ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9], [0]], id: \.self) { row in
                HStack(spacing: key * 0.2) {
                    ForEach(row, id: \.self) { n in
                        Button { tv.digit(n) } label: {
                            Text(verbatim: "\(n)").font(.system(size: key * 0.4, weight: .medium)).monospacedDigit()
                                .frame(width: wide ?? key, height: key)
                                .background(Key.face, in: Capsule())
                                .overlay(Capsule().strokeBorder(Key.edge))
                        }
                        .buttonStyle(Press(scale: 0.9))
                        .accessibilityIdentifier("key\(n)")
                    }
                }
            }
        }
    }
}

/// The iPhone's own volume: only the system's slider may move it.
private struct SystemVolume: UIViewRepresentable {
    private static weak var view: MPVolumeView?

    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        Self.view = v
        return v
    }
    func updateUIView(_ view: MPVolumeView, context: Context) {}

    static func change(_ delta: Float) {
        guard let slider = view?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(min(1, max(0, slider.value + delta)), animated: false)
        slider.sendActions(for: .valueChanged)
    }
}
