import UIKit
import AVFoundation
import AVKit
import MediaPlayer
import VLCKit

/// One thing to play. `key` is the resume key of a film or episode ("m:<id>", "e:<id>"), or the channel's `ref`.
/// The address carries the login: it is never logged and never shown.
struct PlayItem {
    let url: URL
    let title: String
    let number: Int      // channel number in its row (0 when there is none)
    let start: Double    // seconds to start at (films and episodes)
    let key: String
    /// The address AirPlay plays when it is not `url` (a live Xtream channel as `.m3u8`). Never logged.
    var airplayURL: URL? = nil
    /// Episodes: the series (id and name) and the place, kept with the resume position.
    var seriesID: String? = nil
    var seriesTitle: String? = nil
    var season: Int? = nil
    var episode: Int? = nil
}

/// Plays with VLC's engine: every format, every sound track. Live mode (a row of channels) zaps between the items;
/// film mode keeps the screen awake and reports where you are every 20 seconds, on pause and on close.
/// The TV button casts what plays (Chromecast, AirPlay, second screen).
final class PlayerViewController: UIViewController, VLCMediaPlayerDelegate, UIGestureRecognizerDelegate {
    /// Films and episodes only: the item, position and length in seconds, and whether it ended.
    var onProgress: ((PlayItem, Double, Double, Bool) -> Void)?
    /// Live only: the index of the channel now playing.
    var onZap: ((Int) -> Void)?
    var onClose: (() -> Void)?
    /// Live only. Build the channel list shown over the picture (a view controller added as a child); nil: no list button.
    var channelPanel: (@MainActor () -> UIViewController)?
    /// Live only. Builds the previous / now / next panel of an item; nil: no programme button.
    var programmePanel: (@MainActor (PlayItem) -> UIViewController)?
    /// Live only. The programme on air and the next one, for the badge under the channel name.
    var nowProvider: (@MainActor (PlayItem) async -> (Programme?, Programme?))?
    /// Films and episodes only. The item that follows the given one (the next episode); nil: none.
    var nextProvider: (@MainActor (PlayItem) -> PlayItem?)?

    private(set) var items: [PlayItem]
    private(set) var index: Int
    private let live: Bool
    private weak var singleTap: UITapGestureRecognizer?
    private weak var doubleTap: UITapGestureRecognizer?
    /// The item of the pane that has the sound (the only pane, unless multiview is on).
    var current: PlayItem {
        if soundOnSecond, player2 != nil, items2.indices.contains(index2) { return items2[index2] }
        return items[index]
    }
    private let language: String
    private let badgeView = UIView()
    private let badgeLabel = UILabel()
    private var badgeWork: DispatchWorkItem?
    private var startWatch: DispatchWorkItem?
    private var zapAt = Date.distantPast
    private var noSignal = false
    private var panStart = CGPoint.zero
    private let tableName = UILabel()
    private let badgeSub = UILabel()
    private var badgeTask: Task<Void, Never>?
    private let listButton = UIButton(type: .system)
    private let infoButton = UIButton(type: .system)
    private let tableListButton = UIButton(type: .system)
    private let tableInfoButton = UIButton(type: .system)
    private var overlayHost: UIViewController?
    private var overlayDim: UIControl?
    private var overlaySide = true
    private var overlayWide: NSLayoutConstraint?
    private var overlayCompact: NSLayoutConstraint?

    private var player = VLCEngine.makePlayer()   // a fresh one each time the picture moves to or from a TV
    private let videoView = UIView()
    private lazy var renderView: PictureView = live ? PictureView() : FilmPictureView()       // what VLC draws into: in videoView, or on the TV's own window

    // Multiview: a second live channel beside the first (or under it when the view is taller than wide).
    private var player2: VLCMediaPlayer?
    private let videoView2 = PictureView()
    private var begun2 = false
    private var second2 = 0               // which start of the second pane is the latest
    private var items2: [PlayItem] = []
    private var index2 = 0
    private var soundOnSecond = false
    private var pickingSecond = false
    private var started2 = false
    private var zapAt2 = Date.distantPast
    private var startWatch2: DispatchWorkItem?
    private var secondDelegate: PaneDelegate?
    private let label1 = UILabel()
    private let label2 = UILabel()
    private let closeSecondButton = UIButton(type: .system)
    private let soundButton1 = UIButton(type: .system)
    private let soundButton2 = UIButton(type: .system)
    private let paneTag1 = UILabel()
    private let paneTag2 = UILabel()
    private var tagWork1: DispatchWorkItem?
    private var tagWork2: DispatchWorkItem?
    private let multiButton = UIButton(type: .system)
    private var multiConstraints: [NSLayoutConstraint] = []
    private var multiStacked: Bool?
    private var videoTrailingConstraint: NSLayoutConstraint!

    // The programme now and next in the tabletop panel (live).
    private var guideBox: UIView?
    private let tableNowTitle = UILabel()
    private let tableNowRange = UILabel()
    private let tableNowBar = UIProgressView(progressViewStyle: .bar)
    private let tableNext = UILabel()
    private var tableNowProg: Programme?
    private var tableNextProg: Programme?
    private var tableGuideTask: Task<Void, Never>?
    private var tableGuideAt = Date.distantPast

    // Live channels start with a short buffer and take the long one when they stall (see LiveBuffer.swift).
    private var liveBuffer = LiveBuffer()
    private var shortBuffer = false
    private var liveBuffer2 = LiveBuffer()     // the second pane's
    private var shortBuffer2 = false

    // Play on TV
    private let tvButton = UIButton(type: .system)
    private let tableTVButton = UIButton(type: .system)
    private var discoverers: [VLCRendererDiscoverer] = []
    private var renderers: [VLCRendererItem] = []
    private var renderer: VLCRendererItem?  // the Chromecast in use
    private var tvSheet: UIAlertController?
    private weak var tvSource: UIView?
    private var sheetRefresh: DispatchWorkItem?
    private var switching = false           // waiting for a new player on a TV (or back): a stop must not close the screen
    private var switchGeneration = 0
    private var switchedAt = Date.distantPast
    private var switchBaseline: Double?
    private var resumeFloor = 0.0
    private var everStarted = false
    private var knownLength = 0.0
    private var notice = ""
    private var noticeUntil = Date.distantPast
    private static let streamsClosing = DispatchGroup()   // shared: a film waits for the channel's connection to close
    private var stopping: DispatchGroup { Self.streamsClosing }  // players still being stopped
    private var externalWindow: UIWindow?
    private var displayRegistration: AnyObject?   // iOS 27: a UISceneAccessoryRegistration
    // AirPlay: AVPlayer carries the picture, VLC is let go.
    private var airplayHost: AVPlayerViewController?
    private var airplayShown = false
    private var airplayKeeper: AirplayKeeper?
    private var onTV: Bool { renderer != nil || externalWindow != nil }
    /// Fill crops the picture: only on the phone's own screen. A TV always gets the whole picture.
    private var cropping: Bool { fill && !onTV }

    // The next episode offer: a button with a 10 second countdown.
    private let nextBox = UIView()
    private let nextRing = CountdownRing()
    private let nextCount = UILabel()
    private let nextButton = UIButton(type: .system)
    private let nextCancel = UIButton(type: .system)
    private var nextItem: PlayItem?
    private var nextAfterEnd = false
    private var nextLeft = 0
    private var nextTimer: Timer?
    private var nextDismissedKey: String?
    private let controls = UIView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let audioButton = UIButton(type: .system)
    private let subtitleButton = UIButton(type: .system)
    private let fitButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)
    private let tableModeButton = UIButton(type: .system)
    private let tablePanel = UIView()
    private let tableAudioButton = UIButton(type: .system)
    private let tableSubtitleButton = UIButton(type: .system)
    private let tableSpeedButton = UIButton(type: .system)
    private let tableFitButton = UIButton(type: .system)
    private let tableBrightness = UISlider()
    private let tableVolume = MPVolumeView()
    private var tableScrollView: UIScrollView?
    private let tablePlay = UIButton(type: .system)
    private let tableProgress = UISlider()
    private let tableElapsed = UILabel()
    private let tableRemaining = UILabel()
    private var videoBottomConstraint: NSLayoutConstraint!
    private var videoTableHeightConstraint: NSLayoutConstraint!
    private var tablePanelTopConstraint: NSLayoutConstraint!
    private var tablePanelBottomConstraint: NSLayoutConstraint!
    private var tabletopMode = false
    private var hingeIsAvailable = false
    private var hingeIsPartiallyOpen = false
    private var hingeRecheck: DispatchWorkItem?
    private let gestureHint = UILabel()
    private let playButton = UIButton(type: .system)
    private let backButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let slider = UISlider()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()

    private var ticker: Timer?
    private var hideWork: DispatchWorkItem?
    private var scrubbing = false
    private var started = false
    private var pickedAudio = false
    private var closing = false
    private var lastSent = Date.distantPast
    // Fit (the whole picture, subtitles never cut) unless the person chose Fill on this screen shape:
    // the Duo's outer and inner screens, upright or sideways, and tabletop each remember their own choice.
    private var fillChoices: [String: Bool] = (UserDefaults.standard.dictionary(forKey: "iptv.player.fill") as? [String: Bool]) ?? [:]
    private var shownFill: Bool?
    private var screenShape: String {
        if tabletopMode { return "tabletop" }
        let s = videoView.bounds.size
        guard s.width > 0, s.height > 0 else { return "landscape" }
        let r = s.width / s.height
        return r < 1 ? "portrait" : (r >= 1.95 ? "wide" : "landscape")
    }
    private var fill: Bool { player2 == nil && (fillChoices[screenShape] ?? false) }
    private var activePlayer: VLCMediaPlayer {
        if soundOnSecond, let p = player2 { return p }
        return player
    }
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var subtitleRel = 16    // VLC's relative subtitle size: 16 is normal, a bigger number is smaller text
    private var nowPlayingAt = Date.distantPast
    private var shownFit: VLCMediaPlayer.VideoFitMode?
    private var begun = false              // VLC opened what it was last given: until then a "stopped" belongs to what played before
    private var resumeAt = 0.0             // where the film goes on, until VLC has been told
    private var resumeRetried = false
    private var failed = false             // an error is followed by a "stopped", which is not the end
    private var subtitlesWanted = false    // VLC turns on a file's default subtitles by itself: off unless asked for

    // Picture in Picture and narrow windows (Split View)
    private let pipButton = UIButton(type: .system)
    private var pipBeside: [NSLayoutConstraint] = []
    private var pipBelow: [NSLayoutConstraint] = []
    private var rowSizes: [NSLayoutConstraint] = []
    private var heldInBackground = false   // the small window was closed away from the app: nothing plays until it is back
    private var lastPos = 0.0
    private var startedAt = Date.distantPast
    private let playbackRates: [Float] = [0.75, 1, 1.25, 1.5, 2]
    private var playbackRateIndex = 1
    private var brightnessAtPanStart: CGFloat = 0

    // Subtitles to turn on, in order of preference (a Spanish series: ["eng", "fre"]); empty = off.
    private var subtitleLanguages: [String] = []
    private var pickedSubs = false

    /// Shown inside the TV screen (TVView): that screen draws every control and is told what happens here.
    var embedded = false
    var onTap: (() -> Void)?
    var onReveal: (() -> Void)?
    var onFold: ((Bool) -> Void)?
    var onTick: (() -> Void)?
    private(set) var userMuted = false
    private(set) var suspended = false   // nothing is open: a film plays over the channel, or the TV is off
    private(set) var playingNow = false
    private var folded = false

    /// `items` must not be empty. No audio language is forced unless one is given; subtitles are off.
    init(items: [PlayItem], index: Int, live: Bool, audioLanguage: String = "", subtitleLanguages: [String] = []) {
        self.subtitleLanguages = subtitleLanguages.map { $0.lowercased() }.filter { !$0.isEmpty }
        self.items = items
        self.index = items.indices.contains(index) ? index : 0
        self.live = live
        self.language = audioLanguage.lowercased()
        super.init(nibName: nil, bundle: nil)
        self.pickedAudio = self.language.isEmpty
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    // iPhone Duo inner displays do not obey a fixed orientation. Adapt to the current
    // window instead of locking it to landscape, and keep portrait available for folding.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !embedded { requestOuterDisplayLandscapeIfNeeded() }
        applyFill(force: true)
        endAirplay()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Recalculate after any fold, window resize, Split View or rotation.
        layoutTopRow()
        titleLabel.isHidden = view.bounds.width < 540
        if tabletopMode { controls.alpha = 0; controls.isUserInteractionEnabled = false }
        applyFill()
        if shownFill != fill { updateFitIcons() }
        if hingeIsAvailable { updateAutomaticTabletop() }
        updateOverlayLayout()
        updateMultiviewButton()
        let stacked = view.bounds.height > view.bounds.width
        if player2 != nil, multiStacked != stacked { layoutMultiview() }
    }

    /// The app has the whole screen: no Split View and no small window.
    private var fillsTheScreen: Bool {
        guard let window = view.window, let screen = window.windowScene?.screen else { return true }
        let a = window.bounds.size, b = screen.bounds.size
        return abs(max(a.width, a.height) - max(b.width, b.height)) < 2 && abs(min(a.width, a.height) - min(b.width, b.height)) < 2
    }

    /// In a narrow window the Picture in Picture button moves under the close button, and the top buttons sit closer.
    private func layoutTopRow() {
        guard !rowSizes.isEmpty else { return }
        let width = view.bounds.width
        let size: CGFloat = width < 380 ? 36 : 44
        if rowSizes[0].constant != size { rowSizes.forEach { $0.constant = size } }
        let below = width < 540
        if below == pipBelow[0].isActive { return }
        NSLayoutConstraint.deactivate(below ? pipBeside : pipBelow)
        NSLayoutConstraint.activate(below ? pipBelow : pipBeside)
    }

    private func requestOuterDisplayLandscapeIfNeeded() {
        // For the compact outer display, landscape is more comfortable for video.
        // The inner display should resize naturally, without a forced orientation.
        guard traitCollection.horizontalSizeClass == .compact,
              view.bounds.height > view.bounds.width, fillsTheScreen else { return }   // never in Split View
        if #available(iOS 16.0, *) {
            view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
        } else {
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    // MARK: setup

    override func loadView() {
        view = TapView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        videoView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(videoView)
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)
        videoBottomConstraint = videoView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        videoTableHeightConstraint = videoView.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.5)
        videoTrailingConstraint = videoView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        videoTrailingConstraint.isActive = true
        NSLayoutConstraint.activate([
            videoView.topAnchor.constraint(equalTo: view.topAnchor), videoBottomConstraint,
            videoView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controls.topAnchor.constraint(equalTo: view.topAnchor), controls.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor), controls.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        buildControls()
        buildTabletopControls()
        configureTabletopShortcut()
        installAutomaticTabletopDetection()
        if embedded {
            controls.isHidden = true
            badgeView.isHidden = true
            tableModeButton.removeFromSuperview()
        }

        // One tap shows the controls, the next tap hides them, at once. The tap is read from the touches themselves
        // (TapView), not from a tap recognizer: on the iPhone Duo a recognizer on this screen often never fired.
        (view as? TapView)?.onTap = { [weak self] point in self?.handleTap(at: point) }
        if !live {
            // films and episodes: a quick double tap on the left or right still jumps 10 s
            let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
            double.numberOfTapsRequired = 2
            double.delaysTouchesEnded = false
            double.cancelsTouchesInView = false
            double.delegate = self
            view.addGestureRecognizer(double)
            doubleTap = double
        }
        // A vertical swipe on the left adjusts screen brightness.
        // A horizontal swipe scrubs relative to the current playback position.
        let pan = UIPanGestureRecognizer(target: self, action: #selector(videoPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delegate = self
        view.addGestureRecognizer(pan)
        // VLC puts its own tap recognizer on the view it draws into, which swallowed our tap: the picture takes no
        // touches, so every tap reaches the player's own gestures (they are on `view`, around the picture).
        videoView.isUserInteractionEnabled = false

        renderView.frame = videoView.bounds
        renderView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        renderView.isUserInteractionEnabled = false
        videoView.addSubview(renderView)
        startCurrent()
        applyFill(force: true)
        UIApplication.shared.isIdleTimerDisabled = true
        setupPip()

        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        setupRemoteCommands()
        updateFitIcons()
        showControls()
        NotificationCenter.default.addObserver(self, selector: #selector(externalScreenChanged),
                                               name: ExternalSceneDelegate.changed, object: nil)
        registerExternalDisplay()
        updateExternalScreen()
    }

    private func symbol(_ name: String, _ size: CGFloat = 22) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
    }

    private func buildControls() {
        let shade = UIView()
        shade.translatesAutoresizingMaskIntoConstraints = false
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        shade.isUserInteractionEnabled = false
        controls.addSubview(shade)
        NSLayoutConstraint.activate([
            shade.topAnchor.constraint(equalTo: controls.topAnchor), shade.bottomAnchor.constraint(equalTo: controls.bottomAnchor),
            shade.leadingAnchor.constraint(equalTo: controls.leadingAnchor), shade.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
        ])

        for b in [closeButton, audioButton, subtitleButton, fitButton, speedButton, playButton, backButton, forwardButton, listButton, infoButton, tvButton, multiButton] {
            b.translatesAutoresizingMaskIntoConstraints = false
            b.tintColor = .white
            controls.addSubview(b)
        }
        pipButton.translatesAutoresizingMaskIntoConstraints = false
        pipButton.tintColor = .white
        pipButton.setImage(AVPictureInPictureController.pictureInPictureButtonStartImage, for: .normal)
        pipButton.accessibilityLabel = String(localized: "Picture in Picture")
        pipButton.isHidden = true
        pipButton.addTarget(self, action: #selector(pipTapped), for: .touchUpInside)
        controls.addSubview(pipButton)
        closeButton.setImage(symbol("xmark"), for: .normal)
        closeButton.accessibilityLabel = String(localized: "Close")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        audioButton.setImage(symbol("waveform"), for: .normal)
        audioButton.showsMenuAsPrimaryAction = true
        subtitleButton.setImage(symbol("captions.bubble"), for: .normal)
        subtitleButton.showsMenuAsPrimaryAction = true
        fitButton.setImage(symbol("arrow.up.left.and.arrow.down.right"), for: .normal)
        fitButton.accessibilityLabel = String(localized: "Toggle full screen video crop")
        fitButton.accessibilityHint = String(localized: "Switch between filling the screen and showing the whole picture")
        fitButton.addTarget(self, action: #selector(fitTapped), for: .touchUpInside)
        speedButton.setTitle("1×", for: .normal)
        speedButton.isHidden = live
        speedButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .bold)
        speedButton.accessibilityLabel = String(localized: "Playback speed")
        speedButton.addTarget(self, action: #selector(speedTapped), for: .touchUpInside)
        tableModeButton.setImage(symbol("rectangle.split.1x2"), for: .normal)
        tableModeButton.accessibilityLabel = String(localized: "Tabletop mode")
        tableModeButton.addTarget(self, action: #selector(toggleTabletop), for: .touchUpInside)
        tvButton.setImage(symbol("tv"), for: .normal)
        tvButton.accessibilityLabel = String(localized: "Play on TV")
        tvButton.addTarget(self, action: #selector(tvTapped(_:)), for: .touchUpInside)
        multiButton.setImage(symbol("rectangle.split.2x1"), for: .normal)
        multiButton.accessibilityLabel = String(localized: "Multiview")
        multiButton.isHidden = true
        multiButton.addTarget(self, action: #selector(multiTapped), for: .touchUpInside)
        listButton.setImage(symbol("list.bullet"), for: .normal)
        listButton.accessibilityLabel = String(localized: "Channels")
        listButton.addTarget(self, action: #selector(listTapped), for: .touchUpInside)
        listButton.isHidden = !live || channelPanel == nil
        infoButton.setImage(symbol("info.circle"), for: .normal)
        infoButton.accessibilityLabel = String(localized: "Programme")
        infoButton.addTarget(self, action: #selector(infoTapped), for: .touchUpInside)
        infoButton.isHidden = !live || programmePanel == nil
        playButton.setImage(symbol("pause.fill", 40), for: .normal)
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        backButton.setImage(symbol(live ? "backward.end.fill" : "gobackward.10", 30), for: .normal)
        backButton.accessibilityLabel = live ? String(localized: "Previous channel") : String(localized: "Back 10 seconds")
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        forwardButton.setImage(symbol(live ? "forward.end.fill" : "goforward.10", 30), for: .normal)
        forwardButton.accessibilityLabel = live ? String(localized: "Next channel") : String(localized: "Forward 10 seconds")
        forwardButton.addTarget(self, action: #selector(forwardTapped), for: .touchUpInside)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = displayTitle(current)
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        controls.addSubview(titleLabel)

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.textColor = .white
        messageLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.text = String(localized: "Loading…")
        view.addSubview(messageLabel)
        gestureHint.translatesAutoresizingMaskIntoConstraints = false
        gestureHint.textColor = .white
        gestureHint.backgroundColor = Ink.glass
        gestureHint.layer.cornerRadius = 18
        gestureHint.clipsToBounds = true
        gestureHint.textAlignment = .center
        gestureHint.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        gestureHint.isHidden = true
        gestureHint.isUserInteractionEnabled = false
        view.addSubview(gestureHint)

        for l in [elapsedLabel, remainingLabel] {
            l.translatesAutoresizingMaskIntoConstraints = false
            l.textColor = .white
            l.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            l.text = "0:00"
            controls.addSubview(l)
        }
        remainingLabel.textAlignment = .right
        for v in [elapsedLabel, remainingLabel, slider] { v.isHidden = live }
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.minimumTrackTintColor = Ink.brand
        slider.addTarget(self, action: #selector(scrubStarted), for: .touchDown)
        slider.addTarget(self, action: #selector(scrubMoved), for: .valueChanged)
        slider.addTarget(self, action: #selector(scrubEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        controls.addSubview(slider)

        // The channel badge: number in grey, name in violet, on a dark capsule at the top centre.
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.backgroundColor = Ink.glass
        badgeView.layer.cornerRadius = 16
        // a tap on the badge opens the channel list (live, when there is one)
        badgeView.isUserInteractionEnabled = live && channelPanel != nil
        badgeView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(listTapped)))
        badgeView.alpha = 0
        badgeLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        badgeLabel.lineBreakMode = .byTruncatingTail
        badgeLabel.textAlignment = .center
        badgeSub.font = .systemFont(ofSize: 12, weight: .regular)
        badgeSub.textColor = UIColor.white.withAlphaComponent(0.8)
        badgeSub.lineBreakMode = .byTruncatingTail
        badgeSub.textAlignment = .center
        badgeSub.isHidden = true
        let badgeStack = UIStackView(arrangedSubviews: [badgeLabel, badgeSub])
        badgeStack.translatesAutoresizingMaskIntoConstraints = false
        badgeStack.axis = .vertical
        badgeStack.spacing = 1
        badgeView.addSubview(badgeStack)
        view.addSubview(badgeView)
        let safeTop = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            badgeView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            badgeView.topAnchor.constraint(equalTo: safeTop.topAnchor, constant: 12),
            badgeView.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            badgeView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 80),
            badgeView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -80),
            badgeStack.leadingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: 14),
            badgeStack.trailingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: -14),
            badgeStack.topAnchor.constraint(equalTo: badgeView.topAnchor, constant: 6),
            badgeStack.bottomAnchor.constraint(equalTo: badgeView.bottomAnchor, constant: -6),
        ])

        // Without the speed button the sound and subtitle buttons sit next to Fit.
        let subtitleTrailing = live ? fitButton.leadingAnchor : speedButton.leadingAnchor
        let g = controls.safeAreaLayoutGuide
        // gives way first: in a narrow window the (hidden) title must not squeeze the buttons
        let titleLead = titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 56)
        titleLead.priority = .defaultLow
        pipBeside = [pipButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
                     pipButton.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 4)]
        pipBelow = [pipButton.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 10),
                    pipButton.centerXAnchor.constraint(equalTo: closeButton.centerXAnchor)]
        NSLayoutConstraint.activate(pipBeside + [pipButton.widthAnchor.constraint(equalToConstant: 44), pipButton.heightAnchor.constraint(equalToConstant: 44)])
        rowSizes = [fitButton, speedButton, subtitleButton, audioButton, tvButton, listButton, infoButton, multiButton].map { $0.widthAnchor.constraint(equalToConstant: 44) }
        NSLayoutConstraint.activate(rowSizes)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: g.topAnchor, constant: 12), closeButton.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 44), closeButton.heightAnchor.constraint(equalToConstant: 44),
            fitButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), fitButton.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            fitButton.heightAnchor.constraint(equalToConstant: 44),
            speedButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), speedButton.trailingAnchor.constraint(equalTo: fitButton.leadingAnchor, constant: -4),
            speedButton.heightAnchor.constraint(equalToConstant: 44),
            subtitleButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), subtitleButton.trailingAnchor.constraint(equalTo: subtitleTrailing, constant: -4),
            subtitleButton.heightAnchor.constraint(equalToConstant: 44),
            audioButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), audioButton.trailingAnchor.constraint(equalTo: subtitleButton.leadingAnchor, constant: -4),
            audioButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), titleLead,
            listButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), listButton.trailingAnchor.constraint(equalTo: audioButton.leadingAnchor, constant: -4),
            listButton.heightAnchor.constraint(equalToConstant: 44),
            infoButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor), infoButton.trailingAnchor.constraint(equalTo: listButton.leadingAnchor, constant: -4),
            infoButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.trailingAnchor.constraint(equalTo: (live ? multiButton : tvButton).leadingAnchor, constant: -8),

            playButton.centerXAnchor.constraint(equalTo: controls.centerXAnchor), playButton.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 72), playButton.heightAnchor.constraint(equalToConstant: 72),
            backButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor), backButton.trailingAnchor.constraint(equalTo: playButton.leadingAnchor, constant: -28),
            backButton.widthAnchor.constraint(equalToConstant: 56), backButton.heightAnchor.constraint(equalToConstant: 56),
            forwardButton.centerYAnchor.constraint(equalTo: playButton.centerYAnchor), forwardButton.leadingAnchor.constraint(equalTo: playButton.trailingAnchor, constant: 28),
            forwardButton.widthAnchor.constraint(equalToConstant: 56), forwardButton.heightAnchor.constraint(equalToConstant: 56),

            slider.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 64), slider.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -64),
            slider.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -22),
            elapsedLabel.centerYAnchor.constraint(equalTo: slider.centerYAnchor), elapsedLabel.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            elapsedLabel.widthAnchor.constraint(equalToConstant: 44),
            remainingLabel.centerYAnchor.constraint(equalTo: slider.centerYAnchor), remainingLabel.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            remainingLabel.widthAnchor.constraint(equalToConstant: 48),

            messageLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor), messageLabel.topAnchor.constraint(equalTo: playButton.bottomAnchor, constant: 24),
            messageLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32), messageLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
            gestureHint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            gestureHint.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            gestureHint.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            gestureHint.heightAnchor.constraint(equalToConstant: 44),
        ])
        let tvTrailing = (live ? infoButton : audioButton).leadingAnchor
        NSLayoutConstraint.activate([
            tvButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            tvButton.trailingAnchor.constraint(equalTo: tvTrailing, constant: -4),
            tvButton.heightAnchor.constraint(equalToConstant: 44),
            multiButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            multiButton.trailingAnchor.constraint(equalTo: tvButton.leadingAnchor, constant: -4),
            multiButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        buildPaneLabels()
        if !live { buildNextBox() }
        view.bringSubviewToFront(messageLabel)
    }

    // MARK: tabletop player
    private func configureTabletopShortcut() {
        // A persistent entry point, not part of the auto-hiding controls overlay.
        // Without hinge-angle access, the user must be able to reach this button.
        tableModeButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableModeButton)
        tableModeButton.backgroundColor = Ink.glass
        tableModeButton.layer.cornerRadius = 22
        tableModeButton.layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        tableModeButton.layer.borderWidth = 1
        tableModeButton.accessibilityLabel = String(localized: "Tabletop mode")
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            tableModeButton.topAnchor.constraint(equalTo: safe.topAnchor, constant: 66),
            tableModeButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            tableModeButton.widthAnchor.constraint(equalToConstant: 48),
            tableModeButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    // MARK: iPhone Duo hinge-driven tabletop mode
    // iOS 27.1 exposes the live hinge through UIHingeInteraction. Use hinge
    // status for the posture and the active division region for fold direction.
    // A vertical book fold should NOT enter tabletop: only the horizontal
    // tabletop fold places the video above the lower interactive panel.
    private func installAutomaticTabletopDetection() {
        if #available(iOS 27.1, *) {
            let interaction = UIHingeInteraction { [weak self] _, update in
                guard let self else { return }
                guard let hinge = update.hinge else {
                    self.hingeIsAvailable = false
                    self.hingeIsPartiallyOpen = false
                    self.hingeRecheck?.cancel()
                    self.tableModeButton.isHidden = self.tabletopMode
                    return
                }
                self.hingeIsAvailable = true
                self.hingeIsPartiallyOpen = hinge.status == .partiallyOpen
                // On the iPhone Duo we don't display a redundant manual toggle
                // when the automatic hinge listener provides updates.
                self.tableModeButton.isHidden = true
                self.updateAutomaticTabletop()
                // Division geometry can update after the hinge callback.
                self.hingeRecheck?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    self?.updateAutomaticTabletop()
                }
                self.hingeRecheck = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            }
            view.addInteraction(interaction)
        }
    }

    private func updateAutomaticTabletop() {
        guard hingeIsAvailable, !closing else { return }
        if #available(iOS 27.1, *) {
            let space: UIView = embedded ? (view.window ?? view) : view
            let divisions = space.reservedRegions(kind: .division)
            let horizontalFold = divisions.contains {
                $0.isActive && $0.frame.width > $0.frame.height &&
                $0.frame.width > space.bounds.width * 0.55
            }
            let shouldTabletop = hingeIsPartiallyOpen && horizontalFold && player2 == nil
            if embedded {
                if shouldTabletop != folded { folded = shouldTabletop; onFold?(shouldTabletop) }
            } else if shouldTabletop != tabletopMode {
                setTabletop(shouldTabletop)
            }
        }
    }

    // Video is in the top half, our own controls in the bottom half.
    // This is a manual mode because public UIKit geometry does not expose a
    // dependable physical hinge angle. It is not VLC's built-in UI.
    private lazy var tabletopHaptic = UIImpactFeedbackGenerator(style: .light)

    @objc private func tabletopTouchDown(_ sender: UIButton) {
        // A subtle physical confirmation, synchronized with the visual press.
        tabletopHaptic.prepare()
        tabletopHaptic.impactOccurred(intensity: 0.85)
        let still = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration: still ? 0 : 0.10, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            sender.backgroundColor = Ink.pressed
            sender.layer.borderColor = UIColor.white.withAlphaComponent(0.48).cgColor
            if !still { sender.transform = CGAffineTransform(scaleX: 0.97, y: 0.97) }
        }
    }

    @objc private func tabletopTouchUp(_ sender: UIButton) {
        // Let short taps remain visible before the tile gently fades back.
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.28, delay: 0.18, options: [.beginFromCurrentState, .allowUserInteraction]) {
            sender.backgroundColor = sender === self.tablePlay ? Ink.playTile : Ink.tile
            sender.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
            sender.transform = .identity
        }
    }

    private func buildTabletopControls() {
        // Reference-matched Duo dashboard: video above, dark tiled controls below.
        tablePanel.translatesAutoresizingMaskIntoConstraints = false
        tablePanel.backgroundColor = .black
        tablePanel.clipsToBounds = true
        tablePanel.isHidden = true
        view.addSubview(tablePanel)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        tablePanel.addSubview(scroll)
        tableScrollView = scroll
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: tablePanel.topAnchor, constant: 3),
            scroll.leadingAnchor.constraint(equalTo: tablePanel.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: tablePanel.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: tablePanel.safeAreaLayoutGuide.bottomAnchor)
        ])

        let tileColor = Ink.tile
        func tile(_ icon: String, _ label: String, _ action: Selector? = nil) -> UIButton {
            let b = UIButton(type: .system)
            b.setImage(symbol(icon, 22), for: .normal)
            b.tintColor = .white
            b.backgroundColor = tileColor
            b.layer.cornerRadius = 14
            b.layer.borderWidth = 0.6
            b.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
            b.accessibilityLabel = label
            if let action { b.addTarget(self, action: action, for: .touchUpInside) }
            return b
        }
        func configureTile(_ b: UIButton, _ label: String) {
            b.tintColor = .white
            b.backgroundColor = tileColor
            b.layer.cornerRadius = 14
            b.layer.borderWidth = 0.6
            b.layer.borderColor = UIColor.white.withAlphaComponent(0.10).cgColor
            b.accessibilityLabel = label
        }
        func row(_ views: [UIView], _ height: CGFloat) -> UIStackView {
            let stack = UIStackView(arrangedSubviews: views)
            stack.axis = .horizontal
            stack.spacing = 6
            stack.distribution = .fillEqually
            stack.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
            return stack
        }

        let close = tile("xmark", String(localized: "Close video"), #selector(closeTapped))
        let back = live ? tile("backward.end.fill", String(localized: "Previous channel"), #selector(backTapped))
                        : tile("gobackward.10", String(localized: "Back 10 seconds"), #selector(backTapped))
        let forward = live ? tile("forward.end.fill", String(localized: "Next channel"), #selector(forwardTapped))
                           : tile("goforward.10", String(localized: "Forward 10 seconds"), #selector(forwardTapped))
        configureTile(tablePlay, String(localized: "Play or pause"))
        tablePlay.backgroundColor = Ink.playTile
        tablePlay.setImage(symbol("pause.fill", 29), for: .normal)
        tablePlay.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        configureTile(tableAudioButton, String(localized: "Audio tracks"))
        tableAudioButton.setImage(symbol("waveform", 20), for: .normal)
        tableAudioButton.showsMenuAsPrimaryAction = true
        configureTile(tableSubtitleButton, String(localized: "Subtitles"))
        tableSubtitleButton.setImage(symbol("captions.bubble", 20), for: .normal)
        tableSubtitleButton.showsMenuAsPrimaryAction = true
        configureTile(tableSpeedButton, String(localized: "Playback speed"))
        tableSpeedButton.setTitle("1×", for: .normal)
        tableSpeedButton.setTitleColor(.white, for: .normal)
        tableSpeedButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        tableSpeedButton.addTarget(self, action: #selector(speedTapped), for: .touchUpInside)
        configureTile(tableFitButton, String(localized: "Fit or fill video"))
        tableFitButton.setImage(symbol("arrow.up.left.and.arrow.down.right", 20), for: .normal)
        tableFitButton.addTarget(self, action: #selector(fitTapped), for: .touchUpInside)
        configureTile(tableTVButton, String(localized: "Play on TV"))
        tableTVButton.setImage(symbol("tv", 20), for: .normal)
        tableTVButton.addTarget(self, action: #selector(tvTapped(_:)), for: .touchUpInside)
        configureTile(tableListButton, String(localized: "Channels"))
        tableListButton.setImage(symbol("list.bullet", 20), for: .normal)
        tableListButton.addTarget(self, action: #selector(listTapped), for: .touchUpInside)
        tableListButton.isHidden = channelPanel == nil
        configureTile(tableInfoButton, String(localized: "Programme"))
        tableInfoButton.setImage(symbol("info.circle", 20), for: .normal)
        tableInfoButton.addTarget(self, action: #selector(infoTapped), for: .touchUpInside)
        tableInfoButton.isHidden = programmePanel == nil

        // Highlight every tabletop action, including buttons that open native menus.
        for button in [close, back, forward, tablePlay, tableAudioButton,
                       tableSubtitleButton, tableSpeedButton, tableFitButton, tableTVButton, tableListButton, tableInfoButton] {
            button.addTarget(self, action: #selector(tabletopTouchDown(_:)), for: .touchDown)
            button.addTarget(self, action: #selector(tabletopTouchUp(_:)),
                             for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        }

        let header = UIView()
        header.backgroundColor = Ink.header
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
        let brand = UILabel()
        brand.text = "IPTV"
        brand.textColor = Ink.brand
        brand.font = .systemFont(ofSize: 10, weight: .heavy)
        let name = tableName
        name.text = displayTitle(current)
        name.textColor = UIColor.white.withAlphaComponent(0.88)
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        let headerRow = UIStackView(arrangedSubviews: [brand, name])
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerRow.axis = .horizontal
        headerRow.spacing = 10
        headerRow.alignment = .center
        header.addSubview(headerRow)
        NSLayoutConstraint.activate([
            brand.widthAnchor.constraint(equalToConstant: 48),
            headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            headerRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            headerRow.centerYAnchor.constraint(equalTo: header.centerYAnchor)
        ])

        // Match the reference: large central transport tile, compact adjacent controls.
        let first = row(live ? [close, tableAudioButton, tablePlay, tableSubtitleButton]
                             : [close, tableAudioButton, tablePlay, tableSubtitleButton, tableSpeedButton], 58)
        let second = row(live ? [back, tableListButton, tableInfoButton, tableTVButton, tableFitButton, forward]
                              : [back, tableTVButton, tableFitButton, forward], 48)

        tableProgress.minimumValue = 0
        tableProgress.maximumValue = 1
        tableProgress.minimumTrackTintColor = Ink.brand
        tableProgress.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.22)
        tableProgress.transform = CGAffineTransform(scaleX: 1, y: 0.72)
        tableProgress.accessibilityLabel = String(localized: "Playback progress")
        tableProgress.addTarget(self, action: #selector(tableScrubStarted), for: .touchDown)
        tableProgress.addTarget(self, action: #selector(tableScrubMoved), for: .valueChanged)
        tableProgress.addTarget(self, action: #selector(tableScrubEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        for label in [tableElapsed, tableRemaining] {
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            label.textColor = UIColor.white.withAlphaComponent(0.8)
            label.text = "0:00"
        }
        tableRemaining.textAlignment = .right
        tableElapsed.widthAnchor.constraint(equalToConstant: 45).isActive = true
        tableRemaining.widthAnchor.constraint(equalToConstant: 50).isActive = true
        let progressRow = UIStackView(arrangedSubviews: [tableElapsed, tableProgress, tableRemaining])
        progressRow.axis = .horizontal
        progressRow.spacing = 8
        progressRow.alignment = .center
        progressRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 29).isActive = true

        tableBrightness.minimumValue = 0.05
        tableBrightness.maximumValue = 1
        tableBrightness.value = Float(UIScreen.main.brightness)
        tableBrightness.minimumTrackTintColor = .white
        tableBrightness.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        tableBrightness.transform = CGAffineTransform(scaleX: 1, y: 0.80)
        tableBrightness.accessibilityLabel = String(localized: "Screen brightness")
        tableBrightness.addTarget(self, action: #selector(tableBrightnessChanged), for: .valueChanged)
        tableVolume.showsVolumeSlider = true
        tableVolume.showsRouteButton = false
        tableVolume.tintColor = .white
        tableVolume.accessibilityLabel = String(localized: "System volume")
        // MPVolumeView uses a private system slider: match its track/thumb appearance
        // only where UIKit exposes the underlying UISlider, without replacing volume APIs.
        for child in tableVolume.subviews {
            if let volumeSlider = child as? UISlider {
                volumeSlider.minimumTrackTintColor = .white
                volumeSlider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
                volumeSlider.transform = CGAffineTransform(scaleX: 1, y: 0.80)
            }
        }
        func sliderTile(_ icon: String, _ control: UIView) -> UIView {
            let box = UIView()
            box.backgroundColor = tileColor
            box.layer.cornerRadius = 14
            let symbolView = UIImageView(image: symbol(icon, 17))
            symbolView.tintColor = .white
            symbolView.contentMode = .scaleAspectFit
            symbolView.translatesAutoresizingMaskIntoConstraints = false
            control.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(symbolView)
            box.addSubview(control)
            NSLayoutConstraint.activate([
                symbolView.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
                symbolView.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                symbolView.widthAnchor.constraint(equalToConstant: 22),
                control.leadingAnchor.constraint(equalTo: symbolView.trailingAnchor, constant: 7),
                control.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
                // MPVolumeView positions its internal slider above its own center.
                // Compensate so volume and brightness tracks share one baseline.
                control.centerYAnchor.constraint(equalTo: box.centerYAnchor, constant: control is MPVolumeView ? 5 : 0),
                control.heightAnchor.constraint(equalToConstant: 36)
            ])
            return box
        }
        let levels = row([sliderTile("sun.max", tableBrightness), sliderTile("speaker.wave.2", tableVolume)], 46)
        // The programme now and next (live, when there is a guide) sits between the header and the tiles.
        var guide: UIView?
        if live && nowProvider != nil { guide = makeTableGuide(color: tileColor) }
        guideBox = guide
        // A channel has no progress row (and so no seek bar) in the tabletop panel.
        var rows: [UIView] = [header]
        if let guide = guide { rows.append(guide) }
        rows.append(first)
        rows.append(second)
        if !live { rows.append(progressRow) }
        rows.append(levels)
        let stack = UIStackView(arrangedSubviews: rows)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 4
        stack.distribution = .equalSpacing
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 3),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -5),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -10),
            stack.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor, constant: -16)
        ])
        // Fill the full lower half instead of leaving a large unused area.
        // Proportional heights adapt to the Duo's actual fold/window size;
        // minimum touch heights remain enforced for compact windows.
        let hasGuide = guide != nil
        let headerFraction: CGFloat = hasGuide ? 0.08 : 0.09
        let firstFraction: CGFloat = hasGuide ? 0.20 : 0.25
        let secondFraction: CGFloat = hasGuide ? 0.16 : 0.20
        let liveLevels: CGFloat = hasGuide ? 0.24 : 0.30
        let levelsFraction: CGFloat = live ? liveLevels : 0.23
        var sections: [(UIView, CGFloat)] = [(header, headerFraction), (first, firstFraction), (second, secondFraction)]
        if let guide = guide { sections.append((guide, CGFloat(0.22))) }
        if !live { sections.append((progressRow, CGFloat(0.10))) }
        sections.append((levels, levelsFraction))
        for (section, fraction) in sections {
            let proportional = section.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, multiplier: fraction)
            proportional.priority = UILayoutPriority(750)
            proportional.isActive = true
        }
        // Smaller thumb for the seek bar; keep the full slider touch area.
        let thumbSize = CGSize(width: 14, height: 14)
        let thumb = UIGraphicsImageRenderer(size: thumbSize).image { context in
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(origin: .zero, size: thumbSize))
        }
        tableProgress.setThumbImage(thumb, for: .normal)
        tableProgress.setThumbImage(thumb, for: .highlighted)
        tableBrightness.setThumbImage(thumb, for: .normal)
        tableBrightness.setThumbImage(thumb, for: .highlighted)
        for child in tableVolume.subviews {
            if let volumeSlider = child as? UISlider {
                volumeSlider.setThumbImage(thumb, for: .normal)
                volumeSlider.setThumbImage(thumb, for: .highlighted)
            }
        }

        tablePanelTopConstraint = tablePanel.topAnchor.constraint(equalTo: videoView.bottomAnchor)
        tablePanelBottomConstraint = tablePanel.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([
            tablePanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tablePanel.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        updateTabletopMediaMenus()
    }

    /// Title, hours, a violet progress line, and the next programme: filled by `renderTableGuide`.
    private func makeTableGuide(color: UIColor) -> UIView {
        let box = UIView()
        box.backgroundColor = color
        box.layer.cornerRadius = 14
        tableNowTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        tableNowTitle.textColor = .white
        tableNowTitle.lineBreakMode = .byTruncatingTail
        tableNowRange.font = .systemFont(ofSize: 11, weight: .regular)
        tableNowRange.textColor = UIColor.white.withAlphaComponent(0.7)
        tableNowBar.progressTintColor = Ink.brand
        tableNowBar.trackTintColor = UIColor.white.withAlphaComponent(0.22)
        tableNowBar.isHidden = true
        tableNext.font = .systemFont(ofSize: 12, weight: .regular)
        tableNext.textColor = UIColor.white.withAlphaComponent(0.75)
        tableNext.lineBreakMode = .byTruncatingTail
        let column = UIStackView(arrangedSubviews: [tableNowTitle, tableNowRange, tableNowBar, tableNext])
        column.translatesAutoresizingMaskIntoConstraints = false
        column.axis = .vertical
        column.spacing = 3
        box.addSubview(column)
        box.heightAnchor.constraint(greaterThanOrEqualToConstant: 66).isActive = true
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            column.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            column.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            column.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor, constant: 4),
        ])
        return box
    }

    @objc private func tableBrightnessChanged() {
        (view.window?.screen ?? UIScreen.main).brightness = CGFloat(tableBrightness.value)
    }

    private func updateTabletopMediaMenus() {
        // Reuse the same checked actions and VLC track indexes as fullscreen.
        tableAudioButton.menu = audioButton.menu
        tableSubtitleButton.menu = subtitleButton.menu
        tableAudioButton.isEnabled = !(audioButton.menu?.children.isEmpty ?? true)
        tableSubtitleButton.isEnabled = !(subtitleButton.menu?.children.isEmpty ?? true)
        tableAudioButton.alpha = tableAudioButton.isEnabled ? 1 : 0.4
        tableSubtitleButton.alpha = tableSubtitleButton.isEnabled ? 1 : 0.4
    }

    @objc private func toggleTabletop() {
        // Backup manual toggle only applies when the hinge API isn't available.
        guard !hingeIsAvailable, player2 == nil else { return }
        setTabletop(!tabletopMode)
    }

    private func setTabletop(_ enable: Bool) {
        guard enable != tabletopMode else { return }
        if enable && player2 != nil { return }   // no tabletop mode while two channels are on
        hideWork?.cancel()
        // Resolve the previous geometry before animating to the new fold layout.
        view.layoutIfNeeded()
        // Deactivate all constraints from the old mode before activating the new ones.
        // Otherwise Auto Layout may break the video height constraint when the
        // invisible lower control panel still requires a non-zero height.
        if enable {
            videoBottomConstraint.isActive = false
            videoTableHeightConstraint.isActive = true
            tablePanelTopConstraint.isActive = true
            tablePanelBottomConstraint.isActive = true
        } else {
            tablePanelTopConstraint.isActive = false
            tablePanelBottomConstraint.isActive = false
            videoTableHeightConstraint.isActive = false
            videoBottomConstraint.isActive = true
        }
        tabletopMode = enable
        // Keep the panel in the hierarchy during the fold animation to avoid a
        // one-frame flash or jump when switching between player layouts.
        if enable {
            tablePanel.alpha = 0
            tablePanel.isHidden = false
        }
        tableModeButton.isHidden = hingeIsAvailable || enable
        if enable {
            tableBrightness.value = Float(view.window?.screen.brightness ?? UIScreen.main.brightness)
            updateTabletopMediaMenus()
            if live { refreshTableGuide() }
        }
        controls.alpha = enable ? 0 : 1
        controls.isUserInteractionEnabled = !enable
        // Apply the intended video crop immediately, rather than after the
        // animation, so playback does not visibly snap at the end.
        applyFill(force: true)
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.26, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut, .allowUserInteraction]) {
            self.tablePanel.alpha = enable ? 1 : 0
            self.view.layoutIfNeeded()
        } completion: { [weak self] _ in
            guard let self else { return }
            self.tablePanel.isHidden = !self.tabletopMode
            self.tablePanel.alpha = self.tabletopMode ? 1 : 0
            self.applyFill(force: true)
        }
        if !enable { showControls() }
    }

    @objc private func tableScrubStarted() { scrubbing = true; hideWork?.cancel() }
    @objc private func tableScrubMoved() {
        let duration = lengthSeconds()
        tableElapsed.text = clock(Double(tableProgress.value) * duration)
        tableRemaining.text = duration > 0 ? "-" + clock(duration * (1 - Double(tableProgress.value))) : "--:--"
    }
    @objc private func tableScrubEnded() {
        if lengthSeconds() > 0 { player.position = Double(tableProgress.value); pictureJumped() }
        scrubbing = false
    }

    @objc private func showSystemVolume() {
        showGestureHint(String(localized: "Use iPhone volume buttons"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.gestureHint.isHidden = true }
    }

    @objc private func showBrightnessHint() {
        showGestureHint(String(localized: "Swipe up/down on video left side"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.gestureHint.isHidden = true }
    }

    // MARK: showing and hiding the controls

    private func handleTap(at point: CGPoint) {
        guard !closing, overlayHost == nil else { return }
        if player2 != nil {
            // a tap on the other pane gives it the sound
            let onSecond = videoView2.frame.contains(point)
            if onSecond != soundOnSecond {
                setSound(onSecond: onSecond)
                showControls()
                return
            }
        }
        if embedded { onTap?(); return }
        if controls.alpha > 0.5 { hideControls() } else { showControls() }
    }

    private func showControls() {
        if embedded { onReveal?(); return }
        if tabletopMode { return }
        controls.isUserInteractionEnabled = true
        UIView.animate(withDuration: 0.2) { self.controls.alpha = 1 }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.activePlayer.isPlaying, !self.scrubbing else { return }
            self.hideControls()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func hideControls() {
        if embedded || tabletopMode || onTV { return }   // with the picture on the TV the phone is the remote
        UIView.animate(withDuration: 0.25) { self.controls.alpha = 0 } completion: { finished in
            if finished && self.controls.alpha < 0.5 { self.controls.isUserInteractionEnabled = false }
        }
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        guard !live else { return }
        let x = g.location(in: view).x
        if x < view.bounds.width / 2 { player.jumpBackward(10) } else { player.jumpForward(10) }
        showControls()   // the two single taps toggled twice: the controls stay shown after a jump
    }

    // The single tap and the double tap both count: a tap toggles at once, a quick second one also jumps 10 s.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let a: UIGestureRecognizer? = singleTap
        let b: UIGestureRecognizer? = doubleTap
        if gestureRecognizer === a && other === b { return true }
        if gestureRecognizer === b && other === a { return true }
        // a recognizer VLC adds inside the picture never blocks our tap
        if let v = other.view, v.isDescendant(of: videoView) || v.isDescendant(of: videoView2) { return true }
        return false
    }

    // Protect all buttons, sliders and menus from the fullscreen overlay gestures.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var current: UIView? = touch.view
        while let v = current {
            if v is UIControl { return false }
            // the badge and the panel over the picture take their own touches
            if v === badgeView || v === nextBox || (overlayHost != nil && v === overlayHost?.view) { return false }
            current = v.superview
        }
        return true
    }

    // MARK: adaptive gestures
    // UIKit reports the actual active window size even after folding/rotation.
    // This intentionally does not infer hinge angle or ambient light.
    @objc private func videoPan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: view)
        let velocity = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            panStart = point
            brightnessAtPanStart = view.window?.screen.brightness ?? UIScreen.main.brightness
        case .changed:
            let height = max(1, view.bounds.height)
            let width = max(1, view.bounds.width)
            if embedded && live { return }   // the whole picture zaps
            if abs(velocity.y) > abs(velocity.x), point.x < width * 0.5 {
                let newValue = max(0.05, min(1, brightnessAtPanStart - velocity.y / height))
                (view.window?.screen ?? UIScreen.main).brightness = newValue
                let percent = Double(newValue).formatted(.percent.precision(.fractionLength(0)))
                showGestureHint(String(localized: "Brightness \(percent)"))
            } else if !live, abs(velocity.x) > abs(velocity.y), abs(velocity.x) > 20 {
                let seconds = Int((velocity.x / width * 90).rounded())
                showGestureHint(seconds >= 0 ? "+\(seconds)s" : "\(seconds)s")
            }
        case .ended:
            let width = max(1, view.bounds.width)
            if live {
                // A vertical swipe on the right half zaps: up = next channel, down = previous.
                if embedded || panStart.x >= width * 0.5, abs(velocity.y) > abs(velocity.x), abs(velocity.y) > (embedded ? 40 : 60) {
                    zap(velocity.y < 0 ? 1 : -1)
                }
            } else if abs(velocity.x) > abs(velocity.y), abs(velocity.x) > 35 {
                let seconds = Int((velocity.x / width * 90).rounded())
                if seconds > 0 { player.jumpForward(Double(seconds)) }
                if seconds < 0 { player.jumpBackward(Double(-seconds)) }
            }
            gestureHint.isHidden = true
            showControls()
        case .cancelled, .failed:
            gestureHint.isHidden = true
        default: break
        }
    }

    private func showGestureHint(_ text: String) {
        gestureHint.text = text
        gestureHint.isHidden = false
    }

    @objc private func speedTapped() {
        playbackRateIndex = (playbackRateIndex + 1) % playbackRates.count
        let rate = playbackRates[playbackRateIndex]
        player.rate = rate
        let speedLabel = rate == 1 ? "1×" : String(format: "%.2g×", rate)
        speedButton.setTitle(speedLabel, for: .normal)
        tableSpeedButton.setTitle(speedLabel, for: .normal)
        speedButton.accessibilityValue = String(localized: "\(Double(rate).formatted()) times")
        showControls()
    }

    // MARK: the channel list and the programme panel

    @objc private func listTapped() {
        guard live, !closing, let build = channelPanel else { return }
        showOverlay(build(), side: true)
    }

    @objc private func infoTapped() {
        guard live, !closing, let build = programmePanel else { return }
        showOverlay(build(current), side: false)
    }

    /// A panel over the picture: the channel list on the right (about 70% wide, the whole width on a compact screen),
    /// or a card for the programmes. A tap outside closes it.
    private func showOverlay(_ host: UIViewController, side: Bool) {
        closeOverlay()
        hideWork?.cancel()
        let dim = UIControl()
        dim.translatesAutoresizingMaskIntoConstraints = false
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        dim.addTarget(self, action: #selector(closeOverlay), for: .touchUpInside)
        view.addSubview(dim)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        host.didMove(toParent: self)
        overlayHost = host
        overlayDim = dim
        overlaySide = side
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            dim.topAnchor.constraint(equalTo: view.topAnchor), dim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dim.leadingAnchor.constraint(equalTo: view.leadingAnchor), dim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        if side {
            overlayWide = host.view.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.7)
            overlayCompact = host.view.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8)
            NSLayoutConstraint.activate([
                host.view.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
                host.view.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
                host.view.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            ])
        } else {
            let preferred = host.view.widthAnchor.constraint(equalToConstant: 420)
            preferred.priority = UILayoutPriority(750)
            NSLayoutConstraint.activate([
                preferred,
                host.view.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
                host.view.topAnchor.constraint(equalTo: safe.topAnchor, constant: 56),
                host.view.heightAnchor.constraint(equalToConstant: 280),
                host.view.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 16),
                host.view.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -16),
            ])
        }
        updateOverlayLayout()
    }

    /// Wide: the list takes 70% of the width; compact: all of it.
    private func updateOverlayLayout() {
        guard overlayHost != nil, overlaySide else { return }
        let wide = view.bounds.width >= 700
        overlayWide?.isActive = wide
        overlayCompact?.isActive = !wide
    }

    @objc func closeOverlay() {
        guard let host = overlayHost else { return }
        pickingSecond = false
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        overlayDim?.removeFromSuperview()
        overlayHost = nil
        overlayDim = nil
        overlayWide = nil
        overlayCompact = nil
        showControls()
    }

    /// Plays another row of channels (picked in the channel list); the zap list becomes that row.
    func switchTo(items newItems: [PlayItem], index newIndex: Int) {
        guard live, !closing, airplayHost == nil, newItems.indices.contains(newIndex) else { return }
        let picking = pickingSecond
        closeOverlay()
        if suspended {
            items = newItems
            index = newIndex
            resume()
            onZap?(index)
            return
        }
        if picking {
            startSecond(items: newItems, index: newIndex)
            return
        }
        if soundOnSecond, player2 != nil {
            items2 = newItems
            index2 = newIndex
            startSecondCurrent()
            showBadge(newItems[newIndex])
            titleLabel.text = displayTitle(newItems[newIndex])
            return
        }
        items = newItems
        index = newIndex
        startCurrent()
        onZap?(index)
    }

    /// Closes the player, then runs `then` once the screen below shows again.
    func closeAndThen(_ then: @escaping () -> Void) {
        onClose = then
        finish(ended: false)
    }

    // MARK: buttons

    @objc private func closeTapped() { finish(ended: false) }
    @objc private func playTapped() {
        if switching && renderer != nil { return }   // still connecting
        let p = activePlayer
        if p.isPlaying { p.pause() } else { p.play() }
        updatePlayIcon(); showControls()
    }
    @objc private func backTapped() {
        if live { zap(-1) } else { player.jumpBackward(10) }
        showControls()
    }
    @objc private func forwardTapped() {
        if live { zap(1) } else { player.jumpForward(10) }
        showControls()
    }
    @objc private func fitTapped() {
        guard player2 == nil, !onTV else { return }   // two panes and a TV: Fit only
        fillChoices[screenShape] = !fill
        UserDefaults.standard.set(fillChoices, forKey: "iptv.player.fill")
        applyFill(force: true)
        updateFitIcons()
        showControls()
    }

    // In Fill the picture covers the whole view and its edges are cut, never stretched; VLC follows the view's size by itself.
    private func applyFill(force: Bool = false) {
        let size = renderView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        applySubtitleSize()
        let fit: VLCMediaPlayer.VideoFitMode = cropping ? .larger : .smaller
        guard force || fit != shownFit else { return }
        player.videoFitMode = fit
        shownFit = fit
    }

    // Fill enlarges the picture, and the subtitles drawn on it with it. In Fill the subtitles are made smaller
    // by the same amount, so they keep the size they have in Fit; in Fit they are VLC's normal size.
    private func applySubtitleSize() {
        var rel = 16
        let s = renderView.bounds.size
        if cropping, s.width > 0, s.height > 0 {
            var videoAspect: CGFloat = 16.0 / 9.0
            let v = player.videoSize
            if v.width > 0, v.height > 0 { videoAspect = v.width / v.height }
            let screenAspect = s.width / s.height
            let zoom = max(screenAspect / videoAspect, videoAspect / screenAspect)
            rel = min(40, max(16, Int((16 * zoom).rounded())))
        }
        guard rel != subtitleRel else { return }
        subtitleRel = rel
        player.currentSubTitleFontScale = 16 / Float(rel)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.applyFill(force: true) }
    }
    @objc private func scrubStarted() { scrubbing = true; hideWork?.cancel() }
    @objc private func scrubMoved() {
        let len = lengthSeconds()
        elapsedLabel.text = clock(Double(slider.value) * len)
        remainingLabel.text = "-" + clock(max(0, len - Double(slider.value) * len))
    }
    @objc private func scrubEnded() {
        player.position = Double(slider.value)
        pictureJumped()
        scrubbing = false
        showControls()
    }

    private func updateFitIcons() {
        let f = fill
        shownFill = f
        fitButton.setImage(symbol(f ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"), for: .normal)
        fitButton.accessibilityValue = f ? String(localized: "Fill screen") : String(localized: "Fit full image")
        tableFitButton.setImage(symbol(f ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", 20), for: .normal)
        tableFitButton.accessibilityValue = f ? String(localized: "Fill screen") : String(localized: "Fit full image")
    }

    // MARK: Control Center, lock screen, headphones and CarPlay buttons

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ act: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            cmd.isEnabled = true
            remoteTargets.append((cmd, cmd.addTarget(handler: act)))
        }
        on(c.playCommand) { [weak self] _ in self?.remotePlay(true); return .success }
        on(c.pauseCommand) { [weak self] _ in self?.remotePlay(false); return .success }
        on(c.togglePlayPauseCommand) { [weak self] _ in
            guard let self else { return .commandFailed }
            if let av = self.airplayHost?.player { self.remotePlay(av.rate == 0) } else { self.remotePlay(!self.player.isPlaying) }
            return .success
        }
        if live {
            // Channels: next and previous zap; there is nothing to skip or seek.
            c.skipForwardCommand.isEnabled = false
            c.skipBackwardCommand.isEnabled = false
            c.changePlaybackPositionCommand.isEnabled = false
            on(c.nextTrackCommand) { [weak self] _ in
                DispatchQueue.main.async { self?.zap(1) }
                return .success
            }
            on(c.previousTrackCommand) { [weak self] _ in
                DispatchQueue.main.async { self?.zap(-1) }
                return .success
            }
            return
        }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        on(c.skipForwardCommand) { [weak self] _ in self?.player.jumpForward(10); self?.remoteChanged(); return .success }
        on(c.skipBackwardCommand) { [weak self] _ in self?.player.jumpBackward(10); self?.remoteChanged(); return .success }
        on(c.changePlaybackPositionCommand) { [weak self] e in
            guard let self, let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self.player.time = VLCTime(int: Int32(max(0, e.positionTime) * 1000))
            self.remoteChanged(); return .success
        }
    }
    private func remotePlay(_ play: Bool) {
        if let av = airplayHost?.player {
            if play { av.play() } else { av.pause() }
        } else if !switching || renderer == nil {
            if play { player.play() } else { player.pause() }
        }
        remoteChanged()
    }
    private func remoteChanged() {
        DispatchQueue.main.async { [weak self] in self?.updatePlayIcon(); self?.updateNowPlaying(); self?.pictureJumped() }
    }
    private func updateNowPlaying() {
        guard !closing, !suspended, airplayHost == nil else { return }   // AVPlayer's screen writes its own
        nowPlayingAt = Date()
        var info: [String: Any] = [MPMediaItemPropertyTitle: displayTitle(current), MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
                                   MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? Double(player.rate) : 0.0]
        if live {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        } else {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = positionSeconds()
            let len = lengthSeconds()
            if len > 0 { info[MPMediaItemPropertyPlaybackDuration] = len }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    private func clearRemoteCommands() {
        remoteTargets.forEach { $0.0.removeTarget($0.1) }
        remoteTargets.removeAll()
        let c = MPRemoteCommandCenter.shared()
        c.nextTrackCommand.isEnabled = false
        c.previousTrackCommand.isEnabled = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func updatePlayIcon() {
        let p = activePlayer
        let st = p.state
        // a live stream often reports buffering while its picture moves: only a real pause shows the play icon
        let playing: Bool = switching || p.isPlaying || st == .opening || (live && !started && !noSignal)
        playingNow = playing
        playButton.setImage(symbol(playing ? "pause.fill" : "play.fill", 40), for: .normal)
        tablePlay.setImage(symbol(playing ? "pause.fill" : "play.fill", 30), for: .normal)
    }

    // MARK: time

    private func rawSeconds() -> Double { Double(player.time.intValue) / 1000 }
    /// Where the film is, whoever plays it. While the picture changes hands: where it was.
    private func positionSeconds() -> Double {
        if airplayHost != nil && !live { readAirplayPosition(); return lastPos }
        if everStarted && !started { return lastPos }
        let t = rawSeconds()
        // just after a switch the new player may not be at the resume point yet
        if resumeAt > 0 || (t < resumeFloor - 15 && Date().timeIntervalSince(startedAt) < 15) { return resumeFloor }
        return t
    }
    private func lengthSeconds() -> Double {
        if let d = airplayHost?.player?.currentItem?.duration.seconds, d.isFinite, d > 0 { return d }
        if let m = player.media { let v = Double(m.length.intValue) / 1000; if v > 0 { return v } }
        return knownLength
    }

    private func clock(_ s: Double) -> String {
        let t = Int(max(0, s)), h = t / 3600, m = (t % 3600) / 60, x = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, x) : String(format: "%d:%02d", m, x)
    }

    private func tick() {
        guard !closing, !suspended else { return }
        defer { onTick?() }
        if userMuted { applySound() }   // a new stream opens with its sound on
        if airplayHost != nil { airplayTick(); return }
        if Date().timeIntervalSince(nowPlayingAt) > 5 { updateNowPlaying() }
        let len = lengthSeconds(), pos = positionSeconds()
        if len > 0 { knownLength = len }
        if !scrubbing {
            slider.value = len > 0 ? Float(min(1, pos / len)) : 0
            elapsedLabel.text = clock(pos)
            remainingLabel.text = len > 0 ? "-" + clock(max(0, len - pos)) : "--:--"
        }
        if tabletopMode && !scrubbing {
            tableProgress.value = len > 0 ? Float(min(1, pos / len)) : 0
            tableElapsed.text = clock(pos)
            tableRemaining.text = len > 0 ? "-" + clock(max(0, len - pos)) : "--:--"
        }
        updatePlayIcon()
        updatePip()
        if player2 != nil { tickSecond() }
        if live && started && shortBuffer && !switching { watchBuffer() }
        if tabletopMode && live { tickTableGuide() }
        tickNext(len: len, pos: pos)
        // Clear the startup overlay as soon as playback makes measurable progress.
        let moving: Bool = pos > 0.15 && pos != lastTickPos
        lastTickPos = pos
        if switching {
            // the new player counts as started once its time really moves
            let t = rawSeconds()
            if player.isPlaying && t > 0.15 {
                if let base = switchBaseline, t >= base {
                    if t - base >= 1 { switchSucceeded(at: t) }
                } else {
                    switchBaseline = t
                }
            }
        } else if !started && !settling && (moving || (pos > 0.15 && player.isPlaying)) {
            started = true
            everStarted = true
            startWatch?.cancel()
            noSignal = false
            startedAt = Date()
            lastSent = Date()
            applyFill(force: true)
        }
        if (started || switching) && player.state != .error { refreshMessage() }
        if started, !resumeRetried, resumeFloor > 20, renderer == nil, Date().timeIntervalSince(startedAt) > 5 {
            resumeRetried = true
            if rawSeconds() < resumeFloor - 15 && player.isPlaying && lastPos == resumeFloor { resumeAt = resumeFloor; goToResumePoint() }
        }
        if started && pos > 1 { lastPos = pos }
        if started && (!pickedAudio || (!pickedSubs && !subtitleLanguages.isEmpty)) && Date().timeIntervalSince(startedAt) < 12 && Date().timeIntervalSince(startedAt) > 1 { pickLanguage(); pickSubtitles(); rebuildMenus() }
        if started && player.isPlaying && Date().timeIntervalSince(lastSent) > 20 { send(ended: false) }
    }

    private func send(ended: Bool) {
        lastSent = Date()
        guard everStarted, !live else { return }
        let pos = positionSeconds()
        onProgress?(current, pos > 1 ? pos : lastPos, lengthSeconds(), ended)
    }

    // MARK: sound tracks and subtitles

    private func pickLanguage() {
        guard !pickedAudio, !language.isEmpty, let names = player.audioTrackNames as? [String], let ids = player.audioTrackIndexes as? [NSNumber], names.count == ids.count, names.count > 1 else { return }
        pickedAudio = true
        let wanted: [String]
        switch language {
        case "fre", "fra", "fr": wanted = ["french", "français", "[fr", " fre", "fra"]
        case "spa", "es": wanted = ["spanish", "español", "espanol", "castellano", "castilian", "[spa", "[es", " spa"]
        case "jpn", "ja": wanted = ["japanese", "日本語", "[ja", " jpn"]
        default: wanted = ["english", "[en", " eng"]
        }
        for (i, n) in names.enumerated() {
            let low = n.lowercased()
            if wanted.contains(where: { low.contains($0) }) {
                player.currentAudioTrackIndex = ids[i].int32Value
                break
            }
        }
    }

    private static func words(for code: String) -> [String] {
        switch code {
        case "fre", "fra", "fr": return ["french", "français", "francais", "[fr", " fre", "fra"]
        case "spa", "es": return ["spanish", "español", "espanol", "castellano", "[spa", "[es", " spa"]
        default: return ["english", "[en", " eng"]
        }
    }
    // The first wanted subtitle language that the file has (forced or signs-only tracks last).
    private func pickSubtitles() {
        guard !pickedSubs, !subtitleLanguages.isEmpty,
              let names = player.videoSubTitlesNames as? [String], let ids = player.videoSubTitlesIndexes as? [NSNumber],
              names.count == ids.count, names.count > 1 else { return }
        pickedSubs = true
        for code in subtitleLanguages {
            let wanted = Self.words(for: code)
            let matches = names.indices.filter { i in ids[i].int32Value >= 0 && wanted.contains(where: { names[i].lowercased().contains($0) }) }
            let dialogue = matches.first { i in let n = names[i].lowercased(); return !n.contains("forced") && !n.contains("sign") }
            if let i = dialogue ?? matches.first {
                subtitlesWanted = true
                player.currentVideoSubTitleIndex = ids[i].int32Value
                return
            }
        }
    }

    private func rebuildMenus() {
        var audio: [UIAction] = []
        if let names = player.audioTrackNames as? [String], let ids = player.audioTrackIndexes as? [NSNumber], names.count == ids.count {
            for (i, n) in names.enumerated() {
                let id = ids[i].int32Value
                if id < 0 { continue }
                audio.append(UIAction(title: n, state: id == player.currentAudioTrackIndex ? .on : .off) { [weak self] _ in
                    self?.player.currentAudioTrackIndex = id
                    self?.rebuildMenus()
                })
            }
        }
        audioButton.menu = UIMenu(title: String(localized: "Sound"), children: audio)
        audioButton.isHidden = audio.count < 2

        var subs: [UIAction] = []
        if let names = player.videoSubTitlesNames as? [String], let ids = player.videoSubTitlesIndexes as? [NSNumber], names.count == ids.count {
            for (i, n) in names.enumerated() {
                let id = ids[i].int32Value
                subs.append(UIAction(title: n, state: id == player.currentVideoSubTitleIndex ? .on : .off) { [weak self] _ in
                    self?.subtitlesWanted = id >= 0
                    self?.player.currentVideoSubTitleIndex = id
                    self?.rebuildMenus()
                })
            }
        }
        subtitleButton.menu = UIMenu(title: String(localized: "Subtitles"), children: subs)
        subtitleButton.isHidden = subs.count < 2
        if soundOnSecond {   // the second pane has no sound or subtitle choice
            audioButton.isHidden = true
            subtitleButton.isHidden = true
        }
        updateTabletopMediaMenus()
    }

    // MARK: the live buffer

    private func shouldPlay(_ p: VLCMediaPlayer) -> Bool {
        !heldInBackground && (p.state == .playing || p.state == .opening)
    }

    /// A channel is reopened only on this device's own picture: never on AirPlay or a cast, and away from the app
    /// only while the small window is open.
    private var mayReopen: Bool {
        !closing && airplayHost == nil && !onTV && !switching && !heldInBackground
            && (UIApplication.shared.applicationState != .background || floating)
    }

    private func watchBuffer() {
        let now = Date()
        if !liveBuffer.isWatching { liveBuffer.start(at: now) }
        if liveBuffer.tick(time: Int(player.time.intValue), playing: shouldPlay(player), at: now) { takeLongBuffer() }
    }

    func mediaPlayerBufferingChanged(_ progress: Float) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing, self.airplayHost == nil, self.live, self.started, self.shortBuffer, !self.switching else { return }
            if self.liveBuffer.buffering(progress, at: Date()) { self.takeLongBuffer() }
        }
    }

    /// The channel stalled twice: remembered, and reopened once with the long buffer (in a new player, as a zap does).
    private func takeLongBuffer() {
        LongBufferList.add(items[index].key)
        shortBuffer = false
        if mayReopen { reload(fresh: false) }
    }

    // MARK: VLC

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.closing, self.airplayHost == nil else { return }
            if newState == .opening { self.begun = true }
            guard self.begun else { return }   // the channel we just left still reports its end
            if newState == .stopping || newState == .stopped { self.renderView.mediaWillChange() }
            if newState == .playing { self.goToResumePoint() }   // before the first picture
            if self.switching {
                self.switchingStateChanged(newState)
            } else {
                self.playerStateChanged(newState)
            }
            self.updatePlayIcon()
            self.updateNowPlaying()
            self.renderView.refresh()
        }
    }

    private func goToResumePoint() {
        guard resumeAt > 0 else { return }
        player.time = VLCTime(int: Int32(min(resumeAt, 2_000_000) * 1000))
        resumeAt = 0
    }

    private func playerStateChanged(_ state: VLCMediaPlayerState) {
        switch state {
        case .playing:
            noSignal = false
            if !started {
                started = true
                everStarted = true
                startWatch?.cancel()
                startedAt = Date()
                applyFill(force: true)
                lastSent = Date()   // the first report comes 20 s in, after the resume point has landed
                player.currentVideoSubTitleIndex = -1
                applySound()
                holdIfAway()
            }
            refreshMessage()
            loadTracksSoon()
        case .paused:
            send(ended: false)
        case .stopped:
            if live {
                showNoSignal()   // the player stays open: the person zaps or closes
            } else if failed || nextAfterEnd {
                break   // the error, or the offer after the end, is on screen: it decides
            } else if started {
                let len = lengthSeconds()
                // on a Chromecast a stop with no known length is a failure, not the end
                let real = (len <= 0 && renderer == nil) || (len > 0 && lastPos > len - 120)
                if renderer != nil && !real {
                    castFailed()
                } else if real, let upcoming = upcomingEpisode() {
                    if nextItem != nil { playNext() } else { offerNext(upcoming, seconds: 10, afterEnd: true) }
                } else {
                    finish(ended: real)
                }
            } else {
                showPlayError()
            }
        case .error:
            failed = true
            if live {
                showNoSignal()   // a dead channel: a cast stays on the TV
            } else if renderer != nil {
                castFailed()
            } else {
                showPlayError()
            }
        default:
            break
        }
    }

    /// The tracks are known a moment after playing starts.
    private func loadTracksSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, !self.closing else { return }
            self.pickLanguage()
            self.pickSubtitles()
            self.rebuildMenus()
        }
    }

    private func showPlayError() {
        messageLabel.text = String(localized: "This video could not be played.")
        showControls()
    }

    private func refreshMessage() {
        if Date() < noticeUntil {
            messageLabel.text = notice
        } else if noSignal {
            messageLabel.text = String(localized: "No signal")
        } else if let item = renderer {
            messageLabel.text = switching ? String(localized: "Connecting to \(item.name)…") : String(localized: "Playing on \(item.name)")
        } else if !started {
            messageLabel.text = String(localized: "Loading…")
        } else {
            // VLC says "playing" a little before the first picture
            let waiting = Date().timeIntervalSince(startedAt) < 15 && !player.hasVideoOut
            messageLabel.text = waiting ? String(localized: "Loading…") : (externalWindow != nil ? String(localized: "Playing on the TV") : "")
        }
    }

    // MARK: channels and the current item

    private var lastTickPos: Double = -1
    private var settling: Bool { Date().timeIntervalSince(zapAt) < 1.5 }

    private func displayTitle(_ item: PlayItem) -> String {
        live && item.number > 0 ? "\(item.number) \(item.title)" : item.title
    }

    /// Starts the current item: a new media, fresh track choices, and (live) the badge and the watch.
    private func startCurrent() {
        let item = items[index]
        clearNext()
        lastPos = max(0, item.start)
        resumeFloor = 0
        everStarted = false
        knownLength = 0
        titleLabel.text = displayTitle(item)
        tableName.text = displayTitle(item)
        reload(fresh: false)
        if live {
            if !soundOnSecond { showBadge(item) }
            if player2 != nil { showPaneTag(second: false) }
            if tabletopMode { refreshTableGuide() }
        }
        updateNowPlaying()
    }

    /// Loads the current item from `lastPos`, always in a new player, once the one before has closed its stream: giving VLC 4
    /// another channel while it puts up its first picture could freeze the app (it waits for the main thread, which waits for it).
    private func reload(fresh: Bool) {
        switchGeneration += 1
        let generation = switchGeneration
        switching = renderer != nil || (fresh && !live)
        switchedAt = Date()
        zapAt = Date()
        switchBaseline = nil
        started = false
        noSignal = false
        pickedAudio = language.isEmpty
        pickedSubs = false
        lastSent = Date()
        if live {
            everStarted = false
            lastPos = 0
        }
        if live || renderer != nil { armStartWatch() } else { startWatch?.cancel() }
        refreshMessage()
        let go = { [weak self] in
            guard let self, !self.closing, generation == self.switchGeneration else { return }   // only the last of several zaps opens
            self.launch()
        }
        if player.delegate != nil { detachPlayer(go) } else { whenStopped(go) }
    }

    private func launch() {
        guard !closing, !suspended, airplayHost == nil else { return }
        if player.delegate == nil {   // a new player
            player.delegate = self
            player.drawable = renderView
            if let item = renderer, !player.setRendererItem(item) {   // before the first play()
                castFailed()
                return
            }
        }
        switchedAt = Date()
        zapAt = Date()
        begun = false
        failed = false
        subtitlesWanted = false
        guard let media = VLCMedia(url: items[index].url) else {
            if live { showNoSignal() } else { showPlayError() }
            return
        }
        // films and a TV keep the long buffer; a channel starts short unless it has shown it needs the long one
        let long = !live || onTV || LongBufferList.contains(items[index].key)
        shortBuffer = !long
        liveBuffer = LiveBuffer()
        media.addOption(":network-caching=\(long ? LiveBuffer.long : LiveBuffer.short)")
        // not VLC's own start option: VLC 4 would count the time from there and could not go back before it
        resumeAt = !live && lastPos > 5 ? lastPos : 0
        resumeRetried = false
        if !live { resumeFloor = resumeAt }
        if renderer != nil {
            media.addOption(":sout-chromecast-show-perf-warning=0")   // there is no dialog here to answer VLC's question
        }
        renderView.mediaWillChange()
        player.media = media
        player.play()
        applySound()
        applyFill(force: true)
    }

    /// Lets the current player go. Stopping runs off the main thread: a stalled stream must not freeze the screen.
    /// `done` runs once the players being stopped are gone (providers count connections), or after 5 s.
    private func detachPlayer(_ done: @escaping () -> Void) {
        let old = player
        if live { renderView.mediaWillChange() } else { renderView.detach() }   // a channel's small window stays open
        player = VLCEngine.makePlayer()
        subtitleRel = 16
        shownFit = nil
        let group = stopping
        group.enter()
        VLCEngine.retire(old) { group.leave() }
        whenStopped(done)
    }

    private func whenStopped(_ done: @escaping () -> Void) {
        let group = stopping
        DispatchQueue.global().async {
            _ = group.wait(timeout: .now() + 5)
            DispatchQueue.main.async(execute: done)
        }
    }

    /// Next (+1) or previous (-1) channel of the row, wrapping round.
    private func zap(_ delta: Int) {
        guard live, !closing, !suspended, airplayHost == nil else { return }
        // two channels: the buttons, swipes and remote change the one that has the sound
        if soundOnSecond, player2 != nil {
            let n: Int = items2.count
            guard n > 1 else { return }
            index2 = ((index2 + delta) % n + n) % n
            startSecondCurrent()
            showBadge(items2[index2])
            titleLabel.text = displayTitle(items2[index2])
            return
        }
        guard items.count > 1 else { return }
        index = ((index + delta) % items.count + items.count) % items.count
        startCurrent()
        onZap?(index)
    }

    /// 20 s for a channel to start on the phone; 45 s on a Chromecast (films too).
    private func armStartWatch() {
        startWatch?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.closing, self.airplayHost == nil, !self.started else { return }
            if self.switching && self.renderer != nil {
                // VLC may not report its time on a Chromecast: a player that says it is playing is kept
                if self.player.state == .playing || self.player.isPlaying {
                    self.switchSucceeded(at: max(self.rawSeconds(), self.resumeFloor))
                } else if self.live {
                    self.switching = false
                    self.showNoSignal()
                } else {
                    self.castFailed()
                }
            } else if self.live {
                self.showNoSignal()
            }
        }
        startWatch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (renderer != nil ? 45 : 20), execute: work)
    }

    private func showNoSignal() {
        guard !closing else { return }
        started = false
        noSignal = true
        messageLabel.text = String(localized: "No signal")
        showControls()
    }

    private func showBadge(_ item: PlayItem) {
        let text = NSMutableAttributedString()
        if item.number > 0 {
            text.append(NSAttributedString(string: "\(item.number)  ", attributes: [.foregroundColor: UIColor.lightGray]))
        }
        text.append(NSAttributedString(string: item.title, attributes: [.foregroundColor: Ink.brand]))
        badgeLabel.attributedText = text
        refreshProgramme(item)
        badgeWork?.cancel()
        badgeView.layer.removeAllAnimations()
        badgeView.alpha = 1
        if overlayHost == nil { view.bringSubviewToFront(badgeView) }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            UIView.animate(withDuration: 0.4) { self.badgeView.alpha = 0 }
        }
        badgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    /// The programme on air under the channel name, with its hours (when the guide has it).
    private func refreshProgramme(_ item: PlayItem) {
        badgeTask?.cancel()
        badgeSub.isHidden = true
        guard live, let provider = nowProvider else { return }
        badgeTask = Task { [weak self] in
            let now = await provider(item).0
            guard !Task.isCancelled, let self = self, !self.closing, self.current.key == item.key, let p = now else { return }
            self.badgeSub.text = "\(p.title)  \(p.range)"
            self.badgeSub.isHidden = false
        }
    }

    // MARK: leaving

    private func finish(ended: Bool) {
        guard !closing else { return }
        closing = true
        badgeTask?.cancel()
        ticker?.invalidate()
        hideWork?.cancel()
        hingeRecheck?.cancel()
        startWatch?.cancel()
        startWatch2?.cancel()
        badgeWork?.cancel()
        tableGuideTask?.cancel()
        nextTimer?.invalidate()
        if everStarted && !live {
            let pos = positionSeconds()
            onProgress?(current, pos > 1 ? pos : lastPos, lengthSeconds(), ended)
        }
        clearAirplay()
        sheetRefresh?.cancel()
        discoverers.forEach { $0.delegate = nil; $0.stop() }
        discoverers.removeAll()
        updateExternalScreen()   // closing: the picture comes back and the TV is let go
        NotificationCenter.default.removeObserver(self, name: ExternalSceneDelegate.changed, object: nil)
        clearRemoteCommands()
        renderView.detach()
        if embedded {   // what plays next waits for this stream to be closed
            let group = stopping
            group.enter()
            VLCEngine.retire(player) { group.leave() }
        } else {
            VLCEngine.retire(player)
        }
        if let p2 = player2 {
            videoView2.detach()
            VLCEngine.retire(p2)
        }
        UIApplication.shared.isIdleTimerDisabled = false
        // after a film the channel comes back and needs the sound
        if !embedded || live { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        tagWork1?.cancel()
        tagWork2?.cancel()
        if embedded { onClose?(); return }
        // strong: a follow-up (a replay) must run
        (presentingViewController ?? self).dismiss(animated: true) {
            self.onClose?()
        }
    }
}

// MARK: multiview: two live channels side by side

extension PlayerViewController {
    fileprivate func buildPaneLabels() {
        for l in [label1, label2] {
            l.translatesAutoresizingMaskIntoConstraints = false
            l.textColor = .white
            l.font = .systemFont(ofSize: 15, weight: .semibold)
            l.textAlignment = .center
            l.numberOfLines = 2
            l.isHidden = true
            l.isUserInteractionEnabled = false
        }
        view.addSubview(label1)
        NSLayoutConstraint.activate([
            label1.centerXAnchor.constraint(equalTo: videoView.centerXAnchor),
            label1.centerYAnchor.constraint(equalTo: videoView.centerYAnchor),
            label1.leadingAnchor.constraint(greaterThanOrEqualTo: videoView.leadingAnchor, constant: 8),
            label1.trailingAnchor.constraint(lessThanOrEqualTo: videoView.trailingAnchor, constant: -8),
        ])
        closeSecondButton.translatesAutoresizingMaskIntoConstraints = false
        closeSecondButton.setImage(symbol("xmark", 13), for: .normal)
        closeSecondButton.tintColor = .white
        closeSecondButton.backgroundColor = Ink.glass
        closeSecondButton.layer.cornerRadius = 16
        closeSecondButton.accessibilityLabel = String(localized: "Close second channel")
        closeSecondButton.addTarget(self, action: #selector(closeSecondTapped), for: .touchUpInside)
        for b in [soundButton1, soundButton2] {
            b.translatesAutoresizingMaskIntoConstraints = false
            b.backgroundColor = Ink.glass
            b.layer.cornerRadius = 20
            b.accessibilityLabel = String(localized: "Sound on this channel")
        }
        soundButton1.addTarget(self, action: #selector(sound1Tapped), for: .touchUpInside)
        soundButton2.addTarget(self, action: #selector(sound2Tapped), for: .touchUpInside)
        for t in [paneTag1, paneTag2] {
            t.translatesAutoresizingMaskIntoConstraints = false
            t.textColor = .white
            t.font = .systemFont(ofSize: 13, weight: .semibold)
            t.backgroundColor = Ink.glass
            t.layer.cornerRadius = 8
            t.clipsToBounds = true
            t.alpha = 0
            t.isUserInteractionEnabled = false
        }
    }

    /// Puts a small view in a corner of a pane (top-left or bottom-left), inside the safe area.
    fileprivate func place(_ v: UIView, in pane: UIView, top: Bool, inset: CGFloat) {
        let safe = view.safeAreaLayoutGuide
        let lead = v.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 12)
        lead.priority = UILayoutPriority(750)
        let edge: NSLayoutConstraint
        let limit: NSLayoutConstraint
        if top {
            edge = v.topAnchor.constraint(equalTo: pane.topAnchor, constant: inset)
            limit = v.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: inset)
        } else {
            edge = v.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -inset)
            limit = v.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -inset)
        }
        edge.priority = UILayoutPriority(750)
        let side = v.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 12)
        NSLayoutConstraint.activate([lead, edge, limit, side])
    }

    /// The channel name, small, at the top-left of a pane for 4 seconds.
    fileprivate func showPaneTag(second: Bool) {
        guard player2 != nil else { return }
        let tag: UILabel = second ? paneTag2 : paneTag1
        var item: PlayItem = items[index]
        if second, items2.indices.contains(index2) { item = items2[index2] }
        tag.text = "  " + displayTitle(item) + "  "
        tag.layer.removeAllAnimations()
        tag.alpha = 1
        let work = DispatchWorkItem { [weak tag] in
            guard let tag = tag else { return }
            UIView.animate(withDuration: 0.4) { tag.alpha = 0 }
        }
        if second {
            tagWork2?.cancel()
            tagWork2 = work
        } else {
            tagWork1?.cancel()
            tagWork1 = work
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    @objc fileprivate func sound1Tapped() { setSound(onSecond: false) }
    @objc fileprivate func sound2Tapped() { setSound(onSecond: true) }

    /// The Multiview button shows only on a wide view (the Duo's inner screen, an iPad, a phone on its side).
    fileprivate func updateMultiviewButton() {
        let wide: Bool = view.bounds.width >= 700
        let available: Bool = live && channelPanel != nil && wide && player2 == nil && !onTV && airplayHost == nil
        multiButton.isHidden = !available
    }

    /// Splits the screen 50/50 (side by side, or top and bottom when the view is taller than wide), or restores one pane.
    fileprivate func layoutMultiview() {
        NSLayoutConstraint.deactivate(multiConstraints)
        multiConstraints = []
        guard player2 != nil else {
            multiStacked = nil
            videoTrailingConstraint.isActive = true
            videoBottomConstraint.isActive = !tabletopMode
            return
        }
        let stacked = view.bounds.height > view.bounds.width
        multiStacked = stacked
        var list: [NSLayoutConstraint] = []
        if stacked {
            videoTrailingConstraint.isActive = true
            videoBottomConstraint.isActive = false
            list.append(videoView.bottomAnchor.constraint(equalTo: view.centerYAnchor))
            list.append(videoView2.topAnchor.constraint(equalTo: view.centerYAnchor))
            list.append(videoView2.leadingAnchor.constraint(equalTo: view.leadingAnchor))
            list.append(videoView2.trailingAnchor.constraint(equalTo: view.trailingAnchor))
            list.append(videoView2.bottomAnchor.constraint(equalTo: view.bottomAnchor))
        } else {
            videoTrailingConstraint.isActive = false
            videoBottomConstraint.isActive = true
            list.append(videoView.trailingAnchor.constraint(equalTo: view.centerXAnchor))
            list.append(videoView2.leadingAnchor.constraint(equalTo: view.centerXAnchor))
            list.append(videoView2.trailingAnchor.constraint(equalTo: view.trailingAnchor))
            list.append(videoView2.topAnchor.constraint(equalTo: view.topAnchor))
            list.append(videoView2.bottomAnchor.constraint(equalTo: view.bottomAnchor))
        }
        multiConstraints = list
        NSLayoutConstraint.activate(list)
    }

    @objc fileprivate func multiTapped() {
        guard live, !closing, player2 == nil, let build = channelPanel else { return }
        showOverlay(build(), side: true)
        pickingSecond = true   // after showOverlay: closing the old panel clears it
    }

    fileprivate func startSecond(items list: [PlayItem], index i: Int) {
        guard live, !closing, player2 == nil, renderer == nil, airplayHost == nil, list.indices.contains(i) else { return }
        if tabletopMode { setTabletop(false) }
        let p2 = VLCEngine.makePlayer()
        let delegate = PaneDelegate()
        delegate.onChange = { [weak self] state in self?.secondStateChanged(state) }
        delegate.onBuffering = { [weak self] progress in self?.secondBuffering(progress) }
        secondDelegate = delegate
        player2 = p2
        items2 = list
        index2 = i
        started2 = false
        soundOnSecond = false

        videoView2.translatesAutoresizingMaskIntoConstraints = false
        videoView2.isUserInteractionEnabled = false
        videoView2.backgroundColor = .black
        videoView2.playerNow = { [weak self] in self?.player2 }
        videoView2.onChange = { [weak self] open in self?.pipChanged(open) }
        view.insertSubview(videoView2, aboveSubview: videoView)
        view.addSubview(label2)
        view.addSubview(closeSecondButton)
        let extras: [UIView] = [soundButton1, soundButton2, paneTag1, paneTag2]
        for extra in extras { view.addSubview(extra) }
        let edge = closeSecondButton.trailingAnchor.constraint(equalTo: videoView2.trailingAnchor, constant: -8)
        edge.priority = UILayoutPriority(750)
        NSLayoutConstraint.activate([
            label2.centerXAnchor.constraint(equalTo: videoView2.centerXAnchor),
            label2.centerYAnchor.constraint(equalTo: videoView2.centerYAnchor),
            label2.leadingAnchor.constraint(greaterThanOrEqualTo: videoView2.leadingAnchor, constant: 8),
            label2.trailingAnchor.constraint(lessThanOrEqualTo: videoView2.trailingAnchor, constant: -8),
            closeSecondButton.topAnchor.constraint(equalTo: videoView2.topAnchor, constant: 8),
            edge,
            closeSecondButton.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            closeSecondButton.widthAnchor.constraint(equalToConstant: 32),
            closeSecondButton.heightAnchor.constraint(equalToConstant: 32),
            soundButton1.widthAnchor.constraint(equalToConstant: 40),
            soundButton1.heightAnchor.constraint(equalToConstant: 40),
            soundButton2.widthAnchor.constraint(equalToConstant: 40),
            soundButton2.heightAnchor.constraint(equalToConstant: 40),
            paneTag1.heightAnchor.constraint(equalToConstant: 24),
            paneTag2.heightAnchor.constraint(equalToConstant: 24),
            paneTag1.trailingAnchor.constraint(lessThanOrEqualTo: videoView.trailingAnchor, constant: -12),
            paneTag2.trailingAnchor.constraint(lessThanOrEqualTo: videoView2.trailingAnchor, constant: -52),
        ])
        place(soundButton1, in: videoView, top: false, inset: 12)
        place(soundButton2, in: videoView2, top: false, inset: 12)
        place(paneTag1, in: videoView, top: true, inset: 60)
        place(paneTag2, in: videoView2, top: true, inset: 12)
        layoutMultiview()
        view.layoutIfNeeded()
        tableModeButton.isHidden = true
        fitButton.isHidden = true
        messageLabel.isHidden = true
        updateMultiviewButton()
        startSecondCurrent()
        showPaneTag(second: false)
        updateSoundMarks()
        updateExternalScreen()   // two panes: plain mirroring
        applyFill(force: true)
        updateFitIcons()
        showControls()
    }

    /// Starts (or restarts, after a zap) the channel of the second pane in a new player: no subtitles, Fit.
    fileprivate func startSecondCurrent() {
        guard player2 != nil, items2.indices.contains(index2) else { return }
        let item = items2[index2]
        started2 = false
        zapAt2 = Date()
        label2.text = String(localized: "Loading…")
        label2.isHidden = false
        begun2 = false
        shortBuffer2 = false
        armWatch2()
        showPaneTag(second: true)
        second2 += 1
        let generation = second2
        if let used = player2, used.media != nil {
            player2 = VLCEngine.makePlayer()
            let group = stopping
            group.enter()
            VLCEngine.retire(used) { group.leave() }
        }
        DispatchQueue.global().async { [weak self, stopping] in
            _ = stopping.wait(timeout: .now() + 5)
            DispatchQueue.main.async {
                guard let self, !self.closing, generation == self.second2, let p2 = self.player2 else { return }
                guard let media = VLCMedia(url: item.url) else { self.showNoSignal2(); return }
                let long = LongBufferList.contains(item.key)
                self.shortBuffer2 = !long
                self.liveBuffer2 = LiveBuffer()
                media.addOption(":network-caching=\(long ? LiveBuffer.long : LiveBuffer.short)")
                p2.delegate = self.secondDelegate
                p2.drawable = self.videoView2
                p2.media = media
                p2.play()
                self.applySound()
            }
        }
    }

    fileprivate func armWatch2() {
        startWatch2?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.closing, self.player2 != nil, !self.started2 else { return }
            self.showNoSignal2()
        }
        startWatch2 = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    fileprivate func showNoSignal2() {
        guard !closing, player2 != nil else { return }
        started2 = false
        label2.text = String(localized: "No signal")
        label2.isHidden = false
    }

    fileprivate func markSecondStarted() {
        started2 = true
        startWatch2?.cancel()
        label2.text = ""
        label2.isHidden = true
        player2?.currentVideoSubTitleIndex = -1
        applySound()
    }

    fileprivate func secondStateChanged(_ state: VLCMediaPlayerState) {
        guard !closing, player2 != nil else { return }
        if state == .opening { begun2 = true }
        guard begun2 else { return }
        switch state {
        case .playing: markSecondStarted()
        case .stopped, .error: showNoSignal2()
        default: break
        }
        videoView2.refresh()
    }

    /// Every half second: the first pane's message shown in its own pane; the second pane's start.
    fileprivate func tickSecond() {
        let text: String = messageLabel.text ?? ""
        label1.text = text
        label1.isHidden = text.isEmpty
        guard let p2 = player2 else { return }
        if !started2 && p2.isPlaying && p2.time.intValue > 150 { markSecondStarted() }
        guard started2, shortBuffer2 else { return }
        let now = Date()
        if !liveBuffer2.isWatching { liveBuffer2.start(at: now) }
        if liveBuffer2.tick(time: Int(p2.time.intValue), playing: shouldPlay(p2), at: now) { takeLongBuffer2() }
    }

    fileprivate func secondBuffering(_ progress: Float) {
        guard !closing, player2 != nil, started2, shortBuffer2 else { return }
        if liveBuffer2.buffering(progress, at: Date()) { takeLongBuffer2() }
    }

    fileprivate func takeLongBuffer2() {
        guard items2.indices.contains(index2) else { return }
        LongBufferList.add(items2[index2].key)
        shortBuffer2 = false
        if mayReopen { startSecondCurrent() }
    }

    fileprivate func setMuted(_ p: VLCMediaPlayer?, _ muted: Bool) {
        guard let p = p else { return }
        let audio: VLCAudio? = p.audio
        audio?.isMuted = muted
    }

    /// Only the pane that has the sound is heard.
    fileprivate func applySound() {
        guard player2 != nil else {
            setMuted(player, userMuted)
            return
        }
        setMuted(player, userMuted || soundOnSecond)
        setMuted(player2, userMuted || !soundOnSecond)
    }

    /// No frame around a pane. Each pane has a round speaker button: loud on the pane that has the sound, grey slash on the other.
    fileprivate func updateSoundMarks() {
        videoView.layer.borderWidth = 0
        videoView2.layer.borderWidth = 0
        let loud = UIColor.white
        let quiet = UIColor.white.withAlphaComponent(0.55)
        let first: Bool = !soundOnSecond
        soundButton1.setImage(symbol(first ? "speaker.wave.2.fill" : "speaker.slash.fill", 17), for: .normal)
        soundButton1.tintColor = first ? loud : quiet
        soundButton2.setImage(symbol(first ? "speaker.slash.fill" : "speaker.wave.2.fill", 17), for: .normal)
        soundButton2.tintColor = first ? quiet : loud
    }

    /// The sound, the badge and the main controls move to the other pane.
    fileprivate func setSound(onSecond: Bool) {
        guard player2 != nil, soundOnSecond != onSecond else { return }
        soundOnSecond = onSecond
        applySound()
        updateSoundMarks()
        updatePip()
        let item = current
        titleLabel.text = displayTitle(item)
        tableName.text = displayTitle(item)
        showBadge(item)
        rebuildMenus()
        updatePlayIcon()
        updateNowPlaying()
    }

    @objc fileprivate func closeSecondTapped() {
        guard let p2 = player2 else { return }
        startWatch2?.cancel()
        videoView2.detach()
        let group = stopping
        group.enter()
        VLCEngine.retire(p2) { group.leave() }
        let hadSound = soundOnSecond
        player2 = nil
        secondDelegate = nil
        items2 = []
        index2 = 0
        soundOnSecond = false
        pickingSecond = false
        label2.removeFromSuperview()
        closeSecondButton.removeFromSuperview()
        let extras: [UIView] = [soundButton1, soundButton2, paneTag1, paneTag2]
        for extra in extras { extra.removeFromSuperview() }
        tagWork1?.cancel()
        tagWork2?.cancel()
        videoView2.removeFromSuperview()
        layoutMultiview()
        applySound()
        updateSoundMarks()
        label1.isHidden = true
        messageLabel.isHidden = false
        fitButton.isHidden = false
        tableModeButton.isHidden = hingeIsAvailable || tabletopMode
        updateMultiviewButton()
        applyFill(force: true)
        updateFitIcons()
        if hadSound {
            let item = current
            titleLabel.text = displayTitle(item)
            tableName.text = displayTitle(item)
            showBadge(item)
            rebuildMenus()
        }
        updatePlayIcon()
        view.setNeedsLayout()
        updateExternalScreen()
        showControls()
    }

    /// Before the picture leaves for a TV: the pane with the sound becomes the only one, the other is stopped.
    fileprivate func keepSoundPaneOnly() {
        guard player2 != nil else { return }
        let moved: Bool = soundOnSecond && items2.indices.contains(index2)
        if moved {
            items = items2
            index = index2
        }
        soundOnSecond = false
        closeSecondTapped()
        if moved {
            titleLabel.text = displayTitle(current)
            tableName.text = displayTitle(current)
            showBadge(current)
            rebuildMenus()
            onZap?(index)
        }
    }
}

// MARK: tabletop: the programme now and next

extension PlayerViewController {
    fileprivate func refreshTableGuide() {
        tableGuideAt = Date()
        tableGuideTask?.cancel()
        guard live, guideBox != nil, let provider = nowProvider else { return }
        let item = current
        tableGuideTask = Task { [weak self] in
            let result = await provider(item)
            guard !Task.isCancelled, let self = self, !self.closing, self.current.key == item.key else { return }
            self.tableNowProg = result.0
            self.tableNextProg = result.1
            self.renderTableGuide()
        }
    }

    /// Every 30 seconds the guide is read again; in between only the violet line moves.
    fileprivate func tickTableGuide() {
        guard guideBox != nil else { return }
        if Date().timeIntervalSince(tableGuideAt) >= 30 {
            refreshTableGuide()
        } else if let p = tableNowProg {
            tableNowBar.progress = Float(p.fraction())
        }
    }

    fileprivate func renderTableGuide() {
        guard guideBox != nil else { return }
        if let p = tableNowProg {
            tableNowTitle.text = p.title
            tableNowRange.text = p.range
            tableNowBar.progress = Float(p.fraction())
            tableNowBar.isHidden = false
        } else {
            tableNowTitle.text = ""
            tableNowRange.text = ""
            tableNowBar.isHidden = true
        }
        if let n = tableNextProg {
            let style = Date.FormatStyle(date: .omitted, time: .shortened)
            tableNext.text = "\(n.start.formatted(style))  \(n.title)"
        } else {
            tableNext.text = ""
        }
    }
}

// MARK: the next episode

extension PlayerViewController {
    fileprivate func buildNextBox() {
        nextBox.translatesAutoresizingMaskIntoConstraints = false
        nextBox.backgroundColor = Ink.glass
        nextBox.layer.cornerRadius = 20
        nextBox.isHidden = true
        nextRing.translatesAutoresizingMaskIntoConstraints = false
        nextCount.translatesAutoresizingMaskIntoConstraints = false
        nextCount.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        nextCount.textColor = .white
        nextCount.textAlignment = .center
        nextRing.addSubview(nextCount)

        var go = UIButton.Configuration.filled()
        go.title = String(localized: "Next episode")
        go.baseBackgroundColor = Ink.brand
        go.baseForegroundColor = Ink.onBrand
        go.cornerStyle = .capsule
        nextButton.configuration = go
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        var cancel = UIButton.Configuration.plain()
        cancel.title = String(localized: "Cancel")
        cancel.baseForegroundColor = .white
        nextCancel.configuration = cancel
        nextCancel.addTarget(self, action: #selector(nextCancelTapped), for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [nextRing, nextButton, nextCancel])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = 10
        row.alignment = .center
        nextBox.addSubview(row)
        view.addSubview(nextBox)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            nextRing.widthAnchor.constraint(equalToConstant: 40),
            nextRing.heightAnchor.constraint(equalToConstant: 40),
            nextCount.centerXAnchor.constraint(equalTo: nextRing.centerXAnchor),
            nextCount.centerYAnchor.constraint(equalTo: nextRing.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: nextBox.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: nextBox.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: nextBox.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: nextBox.bottomAnchor, constant: -8),
            nextBox.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            nextBox.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -76),
        ])
    }

    /// The item that follows the playing one, unless the person cancelled the offer for it.
    fileprivate func upcomingEpisode() -> PlayItem? {
        guard !live, let provider = nextProvider, nextDismissedKey != current.key else { return nil }
        return provider(current)
    }

    /// In the last 10 seconds of an episode (the length known): the offer appears.
    fileprivate func tickNext(len: Double, pos: Double) {
        guard !live, started, !closing, airplayHost == nil, nextProvider != nil else { return }
        let left = len - pos
        if nextItem != nil {
            // the person went back in the episode: the offer goes away
            if !nextAfterEnd && left > 12 { clearNext() }
            return
        }
        guard len > 30, pos > 0, left > 0, left <= 10, let upcoming = upcomingEpisode() else { return }
        offerNext(upcoming, seconds: max(1, Int(left.rounded(.up))), afterEnd: false)
    }

    fileprivate func offerNext(_ next: PlayItem, seconds: Int, afterEnd: Bool) {
        nextItem = next
        nextAfterEnd = afterEnd
        nextLeft = seconds
        nextCount.text = "\(seconds)"
        nextBox.isHidden = false
        view.bringSubviewToFront(nextBox)
        nextRing.run(seconds: Double(seconds))
        nextTimer?.invalidate()
        nextTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.nextTick() }
    }

    fileprivate func nextTick() {
        guard !closing, nextItem != nil else {
            nextTimer?.invalidate()
            nextTimer = nil
            return
        }
        nextLeft -= 1
        nextCount.text = "\(max(0, nextLeft))"
        if nextLeft <= 0 { playNext() }
    }

    fileprivate func clearNext() {
        nextTimer?.invalidate()
        nextTimer = nil
        nextItem = nil
        nextAfterEnd = false
        nextBox.isHidden = true
        nextRing.stop()
    }

    @objc fileprivate func nextTapped() { playNext() }

    /// Cancel: the offer goes away for this episode. If the episode had already ended, the player closes.
    @objc fileprivate func nextCancelTapped() {
        let ended = nextAfterEnd
        nextDismissedKey = current.key
        clearNext()
        if ended { finish(ended: true) }
    }

    /// Plays the next episode on this same screen: the finished one is reported as seen, the new one starts at 0.
    fileprivate func playNext() {
        guard !closing, let next = nextItem else { return }
        send(ended: true)
        clearNext()
        items = [next]
        index = 0
        startCurrent()
        showControls()
    }
}

// MARK: - Picture in Picture

extension PlayerViewController {
    private func setupPip() {
        renderView.playerNow = { [weak self] in self?.player }
        renderView.onChange = { [weak self] open in self?.pipChanged(open) }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appReturns), name: UIApplication.willEnterForegroundNotification, object: nil)
        updatePip()
    }

    /// The button shows while the small window can open; leaving the app opens it without the button.
    private func updatePip() {
        let free = !closing && !suspended && airplayHost == nil && !onTV
        renderView.follow()
        if player2 != nil { videoView2.follow() }
        renderView.allowed = free && !(player2 != nil && soundOnSecond)
        videoView2.allowed = free && player2 != nil && soundOnSecond
        let view = (soundOnSecond && player2 != nil ? videoView2 : renderView)
        pipButton.isHidden = !PictureView.supported || !free
        pipButton.isEnabled = view.canFloat
        pipButton.alpha = view.canFloat ? 1 : 0.4
    }

    @objc private func pipTapped() {
        (soundOnSecond && player2 != nil ? videoView2 : renderView).toggle()
        showControls()
    }

    private func pictureJumped() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.renderView.refresh() }
    }

    private func pipChanged(_ open: Bool) {
        guard !closing else { return }
        pipButton.setImage(open ? AVPictureInPictureController.pictureInPictureButtonStopImage
                                : AVPictureInPictureController.pictureInPictureButtonStartImage, for: .normal)
        updatePip()
        guard !open else { return }
        // Closed with its X, away from the app: stop playing. (Its other button brings the app back, which is soon in front.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, !self.closing, !self.floating, self.renderer == nil,
                  UIApplication.shared.applicationState == .background else { return }
            self.heldInBackground = true
            self.player.pause()
            self.player2?.pause()
            self.updateNowPlaying()
        }
    }
    private var floating: Bool { renderView.isFloating || videoView2.isFloating }

    /// The app is in front again: the picture goes back to its place.
    @objc private func appReturns() {
        heldInBackground = false
        renderView.stopFloating()
        videoView2.stopFloating()
    }

    /// Something started while the app was away and its small window closed: it waits.
    private func holdIfAway() {
        if heldInBackground && UIApplication.shared.applicationState == .background { player.pause() } else { heldInBackground = false }
    }

    func mediaPlayerTrackSelected(_ trackType: VLCMedia.TrackType, selectedId: String, unselectedId: String) {
        guard trackType == .text, !subtitlesWanted, !closing else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing, !self.subtitlesWanted, self.player.currentVideoSubTitleIndex >= 0 else { return }
            self.player.currentVideoSubTitleIndex = -1
        }
    }
}

// MARK: - Play on TV

extension PlayerViewController: VLCRendererDiscovererDelegate {

    // MARK: Chromecast

    private func rememberPosition() {
        guard started, !live else { return }
        let pos = positionSeconds()
        if pos > 1 { lastPos = pos }
        let len = lengthSeconds()
        if len > 0 { knownLength = len }
    }

    /// Carries on from the same place (live: the same channel) on a Chromecast, or (nil) on the phone.
    private func switchPlayback(to item: VLCRendererItem?) {
        guard !closing, airplayHost == nil else { return }
        if nextAfterEnd { playNext() }   // the episode is over: the next one is what moves
        clearNext()
        rememberPosition()
        resumeFloor = live ? 0 : lastPos
        renderer = item
        reload(fresh: true)
        updateExternalScreen()
    }

    private func switchSucceeded(at time: Double) {
        switching = false
        started = true
        everStarted = true
        noSignal = false
        startWatch?.cancel()
        startedAt = Date()
        lastSent = Date()
        player.currentVideoSubTitleIndex = -1
        let rate = playbackRates[playbackRateIndex]
        if !live && rate != 1 { player.rate = rate }
        if resumeFloor > 20 && time < resumeFloor - 15 {   // the start time was not taken
            player.time = VLCTime(int: Int32(min(resumeFloor, 2_000_000) * 1000))
        }
        applySound()
        loadTracksSoon()
        updateModes()
    }

    private func switchingStateChanged(_ state: VLCMediaPlayerState) {
        if renderer != nil {
            let gone = state == .stopped && Date().timeIntervalSince(switchedAt) > 3
            guard state == .error || gone else { return }
            if live {   // a dead channel: the cast stays
                switching = false
                startWatch?.cancel()
                showNoSignal()
            } else {
                castFailed()
            }
        } else if state == .error || state == .stopped {   // a film coming back to the phone
            let len = lengthSeconds()
            if state == .stopped && len > 0 && lastPos > len - 120 {
                switching = false
                if let upcoming = upcomingEpisode() { offerNext(upcoming, seconds: 10, afterEnd: true) } else { finish(ended: true) }
            } else {
                switching = false
                failed = true
                showPlayError()
            }
        }
    }

    private func castFailed() {
        guard !closing, let item = renderer else { return }
        notice = String(localized: "Could not play on \(item.name).")
        noticeUntil = Date().addingTimeInterval(6)
        switchPlayback(to: nil)
    }

    private func updateModes() {
        guard !closing else { return }
        let casting = Ink.brand
        tvButton.tintColor = renderer != nil ? casting : .white
        tableTVButton.tintColor = renderer != nil ? casting : .white
        fitButton.isHidden = onTV || player2 != nil
        tableFitButton.isEnabled = !onTV
        tableFitButton.alpha = onTV ? 0.4 : 1
        updateMultiviewButton()
        if started || switching || noSignal { refreshMessage() }
        applyFill(force: true)
        showControls()
    }

    // MARK: second screen (Screen Mirroring, cable)

    /// From iOS 27 the system offers the external screen only to a screen that registers for it.
    private func registerExternalDisplay() {
        if #available(iOS 27.0, *) {
            let configuration = UISceneConfiguration()
            configuration.delegateClass = ExternalSceneDelegate.self
            let accessory = UISceneAccessory.externalNonInteractive(sceneConfiguration: configuration)
            displayRegistration = registerSceneAccessory(accessory)
        }
    }

    @objc private func externalScreenChanged() { updateExternalScreen() }

    /// With a TV connected as a screen, the picture alone goes there, full screen; the controls stay on the phone.
    /// With two panes the TV keeps plain mirroring.
    private func updateExternalScreen() {
        let unwanted = closing || suspended || renderer != nil || airplayHost != nil || player2 != nil
        let scene: UIWindowScene? = unwanted ? nil : ExternalSceneDelegate.current
        if let window = externalWindow, scene == nil || window.windowScene !== scene {
            renderView.frame = videoView.bounds
            videoView.addSubview(renderView)
            window.isHidden = true
            window.windowScene = nil
            externalWindow = nil
        }
        if let scene, externalWindow == nil {
            let window = UIWindow(windowScene: scene)
            let page = UIViewController()
            page.view.backgroundColor = .black
            page.view.frame = window.bounds
            window.rootViewController = page
            window.isHidden = false
            renderView.frame = page.view.bounds
            page.view.addSubview(renderView)
            externalWindow = window
        }
        if #available(iOS 27.0, *), let registration = displayRegistration as? UISceneAccessoryRegistration,
           registration.isEnabled == unwanted {
            registration.isEnabled = !unwanted
        }
        updateModes()
    }

    // MARK: the TV button

    @objc private func tvTapped(_ sender: UIButton) {
        guard !closing, airplayHost == nil else { return }
        hideWork?.cancel()
        startDiscovery()
        presentTVSheet(from: sender, animated: true)
    }

    /// Only on first use, so that iOS asks for the local network only then.
    private func startDiscovery() {
        guard discoverers.isEmpty else { return }
        for description in VLCRendererDiscoverer.list() ?? [] {
            guard let discoverer = VLCRendererDiscoverer(name: description.name) else { continue }
            discoverer.delegate = self
            if discoverer.start() { discoverers.append(discoverer) }
        }
    }

    private func presentTVSheet(from source: UIView, animated: Bool) {
        guard !closing, presentedViewController == nil else { return }
        let searching = renderers.isEmpty && renderer == nil
        // what interrupted the last AirPlay, if anything did: a screenshot of it tells what to repair
        let report = AirplayKeeper.lastReport.map { String(localized: "Last AirPlay, interrupted after\n\($0)") }
        let sheet = UIAlertController(title: String(localized: "Play on TV"), message: searching && report == nil ? String(localized: "Looking for devices…") : report, preferredStyle: .actionSheet)
        if let current = renderer {
            sheet.addAction(UIAlertAction(title: String(localized: "Stop casting to \(current.name)"), style: .destructive) { [weak self] _ in
                self?.tvSheet = nil
                self?.noticeUntil = Date.distantPast
                self?.switchPlayback(to: nil)
            })
        }
        for item in renderers where item.name != renderer?.name {
            sheet.addAction(UIAlertAction(title: item.name, style: .default) { [weak self] _ in
                self?.tvSheet = nil
                self?.noticeUntil = Date.distantPast
                self?.keepSoundPaneOnly()
                self?.switchPlayback(to: item)
            })
        }
        sheet.addAction(UIAlertAction(title: "AirPlay", style: .default) { [weak self] _ in
            self?.tvSheet = nil
            self?.airplayTapped()
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
            self?.tvSheet = nil
            self?.showControls()
        })
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.bounds
        tvSheet = sheet
        tvSource = source
        present(sheet, animated: animated)
    }

    /// Devices turn up seconds later: the open sheet is replaced by a fresh one.
    private func scheduleSheetRefresh() {
        sheetRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.closing, let sheet = self.tvSheet, self.presentedViewController === sheet,
                  !sheet.isBeingDismissed, let source = self.tvSource else { return }
            if sheet.isBeingPresented { self.scheduleSheetRefresh(); return }
            sheet.dismiss(animated: false) { [weak self] in
                self?.tvSheet = nil
                self?.presentTVSheet(from: source, animated: false)
            }
        }
        sheetRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func rendererDiscovererItemAdded(_ rendererDiscoverer: VLCRendererDiscoverer, item: VLCRendererItem) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing else { return }
            self.renderers.removeAll { $0.name == item.name }
            self.renderers.append(item)
            self.scheduleSheetRefresh()
        }
    }

    func rendererDiscovererItemDeleted(_ rendererDiscoverer: VLCRendererDiscoverer, item: VLCRendererItem) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing else { return }
            self.renderers.removeAll { $0.name == item.name }
            self.scheduleSheetRefresh()
        }
    }

    // MARK: AirPlay

    /// VLC cannot send its picture over AirPlay: VLC stops and AVPlayer plays the same item (a live channel as HLS).
    private func airplayTapped() {
        guard !closing, airplayHost == nil else { return }
        if nextAfterEnd { playNext() }
        let item = current
        let playable = live || ["mp4", "m4v", "mov", "m3u8"].contains(item.url.pathExtension.lowercased())
        let target: URL = live ? (item.airplayURL ?? item.url) : item.url
        if playable && Feed.isWeb(target.absoluteString) { startAirplay(target) } else { showMirroringHelp() }
    }

    private func showMirroringHelp() {
        guard !closing else { return }
        // two whole sentences: "channel" and "video" do not take the same words in every language
        let message = live
            ? String(localized: "This channel can't be sent by AirPlay directly. Open Control Center, tap Screen Mirroring and pick your TV. The picture fills the TV and the controls stay here.")
            : String(localized: "This video can't be sent by AirPlay directly. Open Control Center, tap Screen Mirroring and pick your TV. The picture fills the TV and the controls stay here.")
        let alert = UIAlertController(title: String(localized: "Use Screen Mirroring"),
                                      message: message,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(alert, animated: true)
    }

    private func startAirplay(_ target: URL) {
        keepSoundPaneOnly()
        clearNext()
        rememberPosition()
        let resumeAt: Double = live ? 0 : lastPos
        hideWork?.cancel()
        startWatch?.cancel()
        renderer = nil
        switching = false
        switchGeneration += 1
        noticeUntil = Date.distantPast
        noSignal = false
        started = false
        pickedAudio = language.isEmpty
        pickedSubs = false
        lastSent = Date()

        let host = AVPlayerViewController()
        host.allowsPictureInPicturePlayback = false   // PiP would close this screen and hand the picture back to VLC
        host.modalPresentationStyle = .fullScreen
        airplayHost = host
        airplayShown = false
        // VLC's connection is closed first: many providers allow only one
        detachPlayer { [weak self] in self?.openAirplay(host, target: target, resumeAt: resumeAt) }
        updateExternalScreen()
    }

    private func openAirplay(_ host: AVPlayerViewController, target: URL, resumeAt: Double) {
        guard !closing, airplayHost === host else { return }
        if presentedViewController != nil {   // the sheet is still leaving
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.openAirplay(host, target: target, resumeAt: resumeAt)
            }
            return
        }
        // VLC switches the app's sound off when it stops: on again, or iOS cuts AirPlay in the background
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let avPlayer = AVPlayer()
        let keeper = AirplayKeeper(player: avPlayer, url: target, live: live, start: resumeAt)
        keeper.gaveUp = { [weak self] why in self?.airplayFailed(why) }
        keeper.ended = { [weak self] in self?.airplayReachedEnd() }
        airplayKeeper = keeper
        host.player = avPlayer
        present(host, animated: true) { [weak self] in
            self?.airplayShown = true
            keeper.play()
        }
    }

    /// Films: keeps lastPos at AVPlayer's position, once it has reached the resume point.
    private func readAirplayPosition() {
        guard let t = airplayKeeper?.position else { return }
        lastPos = t
        everStarted = true
    }

    private func airplayTick() {
        guard let host = airplayHost else { return }
        if airplayShown && host.presentingViewController == nil { endAirplay(); return }
        airplayKeeper?.tick()
        readAirplayPosition()
        let playing = (host.player?.rate ?? 0) > 0
        if !live && playing && everStarted && Date().timeIntervalSince(lastSent) > 20 {
            lastSent = Date()
            onProgress?(current, lastPos, lengthSeconds(), false)
        }
    }

    private func clearAirplay() {
        airplayKeeper?.stop()
        airplayKeeper = nil
        airplayHost?.player?.pause()
        airplayHost?.player = nil
        airplayHost = nil
        airplayShown = false
    }

    /// Back from the AirPlay screen: VLC takes over again, at AVPlayer's position (films), or on the live channel.
    private func endAirplay() {
        guard let host = airplayHost, airplayShown, host.presentingViewController == nil else { return }
        readAirplayPosition()
        let len = lengthSeconds()
        if len > 0 { knownLength = len }
        clearAirplay()
        guard !closing else { return }
        if !live && everStarted { onProgress?(current, lastPos, knownLength, false) }
        switchPlayback(to: nil)
        showControls()
    }

    private func airplayFailed(_ why: String) {
        guard !closing, let host = airplayHost else { return }
        if host.isBeingPresented {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.airplayFailed(why) }
            return
        }
        host.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            let played = self.airplayKeeper?.everPlayed ?? false
            self.endAirplay()
            if !played { self.showMirroringHelp(); return }
            let alert = UIAlertController(title: String(localized: "AirPlay stopped"), message: String(localized: "The stream could not be reopened after several tries.\n(\(why))"), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
            self.present(alert, animated: true)
        }
    }

    private func airplayReachedEnd() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing, let host = self.airplayHost else { return }
            let len = self.lengthSeconds()
            if self.knownLength > 0 && len < self.knownLength - 300 {
                // a much shorter file than the film: not the end of the film
                host.dismiss(animated: true) { [weak self] in self?.endAirplay() }
                return
            }
            if len > 0 {
                self.lastPos = len
                self.knownLength = len
            }
            self.everStarted = true
            if let upcoming = self.upcomingEpisode() {
                self.send(ended: true)
                self.clearAirplay()
                self.messageLabel.text = ""
                host.dismiss(animated: true) { [weak self] in
                    guard let self, !self.closing else { return }
                    self.offerNext(upcoming, seconds: 10, afterEnd: true)
                    self.showControls()
                }
            } else {
                self.finish(ended: true)
            }
        }
    }
}


/// The player's own view: a short touch that barely moves is a tap. Buttons, sliders and menus keep their touches
/// (they never pass them on), so only touches on the picture and on the empty parts of the controls get here.
final class TapView: UIView {
    var onTap: ((CGPoint) -> Void)?
    private var downAt: Date?
    private var downPoint: CGPoint = .zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard let t = touches.first, (event?.allTouches?.count ?? 1) == 1 else { downAt = nil; return }
        downAt = Date()
        downPoint = t.location(in: self)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard let t = touches.first, downAt != nil else { return }
        let p = t.location(in: self)
        let dx: CGFloat = p.x - downPoint.x
        let dy: CGFloat = p.y - downPoint.y
        if dx * dx + dy * dy > 144 { downAt = nil }   // moved more than 12 pt: a swipe, not a tap
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard let start = downAt else { return }
        downAt = nil
        guard Date().timeIntervalSince(start) < 0.5 else { return }
        onTap?(downPoint)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        downAt = nil
    }
}

// MARK: - Inside the TV screen

/// What TVView's own controls ask of the player.
extension PlayerViewController {
    struct Track: Identifiable {
        let id: Int32
        let name: String
        let on: Bool
    }

    func step(_ delta: Int) { zap(delta) }
    func togglePlay() { playTapped() }
    func toggleFit() { fitTapped() }
    func togglePip() { pipTapped() }
    func leave() { finish(ended: false) }

    var fills: Bool { fill }
    var canFit: Bool { player2 == nil && !onTV }
    var isOnTV: Bool { onTV }
    var hasPip: Bool { PictureView.supported && !onTV }
    var canPip: Bool { (soundOnSecond && player2 != nil ? videoView2 : renderView).canFloat }
    var hasTwo: Bool { player2 != nil }
    var canSplit: Bool { live && player2 == nil && !onTV && airplayHost == nil && !suspended }
    var position: Double { positionSeconds() }
    var length: Double { lengthSeconds() }
    var rate: Float { playbackRates[playbackRateIndex] }
    var isSilent: Bool { noSignal }

    func jump(_ seconds: Double) {
        if seconds < 0 { player.jumpBackward(-seconds) } else { player.jumpForward(seconds) }
        pictureJumped()
    }

    func seek(to fraction: Double) {
        player.position = Double(max(0, min(1, fraction)))
        pictureJumped()
    }

    func nextSpeed() { speedTapped() }

    func setUserMuted(_ muted: Bool) {
        userMuted = muted
        applySound()
    }

    var audioTracks: [Track] {
        tracks(player.audioTrackNames, player.audioTrackIndexes, player.currentAudioTrackIndex).filter { $0.id >= 0 }
    }
    var subtitleTracks: [Track] {
        tracks(player.videoSubTitlesNames, player.videoSubTitlesIndexes, player.currentVideoSubTitleIndex)
    }
    private func tracks(_ names: [Any]?, _ ids: [Any]?, _ current: Int32) -> [Track] {
        guard let names = names as? [String], let ids = ids as? [NSNumber], names.count == ids.count else { return [] }
        return zip(names, ids).map { Track(id: $1.int32Value, name: $0, on: $1.int32Value == current) }
    }
    func pickAudio(_ id: Int32) {
        player.currentAudioTrackIndex = id
        rebuildMenus()
    }
    func pickSubtitle(_ id: Int32) {
        subtitlesWanted = id >= 0
        player.currentVideoSubTitleIndex = id
        rebuildMenus()
    }

    func openTV() {
        guard !closing, airplayHost == nil else { return }
        startDiscovery()
        presentTVSheet(from: gestureHint, animated: true)
    }

    /// A second channel beside the first one.
    func openSecond(items list: [PlayItem], index i: Int) { startSecond(items: list, index: i) }
    func closeSecond() { closeSecondTapped() }

    /// Closes the channel's stream and keeps the channel: a provider counts connections, and a film needs its own.
    func suspend() {
        guard !suspended, !closing else { return }
        keepSoundPaneOnly()
        suspended = true
        switchGeneration += 1
        startWatch?.cancel()
        sheetRefresh?.cancel()
        renderer = nil
        switching = false
        started = false
        noSignal = false
        renderView.stopFloating()
        if player.delegate != nil { detachPlayer {} }
        messageLabel.text = ""
        clearRemoteCommands()
        updatePip()
        updateExternalScreen()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func resume() {
        guard suspended, !closing else { return }
        suspended = false
        try? AVAudioSession.sharedInstance().setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        setupRemoteCommands()
        updatePip()
        updateExternalScreen()
        startCurrent()
    }
}
