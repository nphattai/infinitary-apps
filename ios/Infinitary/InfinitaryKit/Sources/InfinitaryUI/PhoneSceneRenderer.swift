import InfinitaryKit
import Metal
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// INF-2566 (the captain's approved B): the crew scene draws on a render thread of its own, on its own display clock,
/// so work on the main thread (a board read, a card's web view, SwiftUI's layout) no longer holds the motion.
/// The main thread only hands it new inputs - the roster, the state, the pan - when they change; it never observes
/// a display tick. The painters are the scene's own (`ScenePen`), so the drawing and the motion stay the desktop's.
/// The pen records each frame for the graphics chip (`PenBatch`, `ScenePenGPU`, INF-3851 piece 2), which draws it
/// straight into the drawable, so this thread paints no pixels itself.
public final class PhoneSceneRenderer: NSObject, @unchecked Sendable {
    /// Everything one frame draws from that the main thread owns.
    public struct Input {
        public var roster: PhoneSceneRoster
        public var state: PhoneCharacter.State
        /// The first mate shortening its conversation (CharacterCinch).
        public var fold = CharacterFold()
        /// A settled drawing: Reduce Motion, hidden, behind a record or in the background.
        public var still: Bool
        /// The clock advances; a stopped clock leaves the scene standing where it is, as under an open summary.
        public var running: Bool
        /// Where the scene's origin sits in the scroller's content.
        public var offset: CGSize
        public var palette: CharacterPainter.Palette
        /// The crewmate keyboard browsing selected, by its touch identity.
        public var selection: String?
        /// The crewmate whose summary is open, by task and computer, which wears the desktop's corner brackets.
        public var bracketed: (task: String, computer: String)?
        /// The project in light (`PhoneFocusLight`): every other project's crew keep a quarter of their light. Nil lights all.
        public var lit: String?
        /// Whether `lit` names a computer: a grouped crewmate's rest lights its computer's crew across every group, while the
        /// held focus still lights a project (the desktop's `restedLight` with `computerOf`).
        public var litComputer = false
        /// Names the drawing for the DEBUG frame sample (`characterEvidenceSource`).
        public var source = ""

        public init(
            roster: PhoneSceneRoster,
            state: PhoneCharacter.State,
            fold: CharacterFold = CharacterFold(),
            still: Bool,
            running: Bool,
            offset: CGSize = .zero,
            palette: CharacterPainter.Palette,
            selection: String? = nil,
            bracketed: (task: String, computer: String)? = nil,
            lit: String? = nil,
            litComputer: Bool = false,
            source: String = ""
        ) {
            self.roster = roster; self.state = state; self.fold = fold; self.still = still; self.running = running
            self.offset = offset; self.palette = palette; self.selection = selection; self.bracketed = bracketed
            self.lit = lit; self.litComputer = litComputer; self.source = source
        }
    }

    public let character = CharacterMotion()
    public let crew = PhoneSceneMotion()

    private let lock = NSLock()
    // Guarded by `lock`: written on the main thread, read by the render thread at each frame.
    private var input: Input?
    private var pan = CGPoint.zero
    private var size = CGSize.zero
    private var scale: CGFloat = 1
    private var layer: CAMetalLayer?
    private var device: MTLDevice?
    private var thread: Thread?
    /// Each attached surface's render thread; a thread whose surface has gone draws nothing more and ends.
    private var generation = 0
    /// The most frames a second the surface's screen shows.
    private var screenRate = 60
    private var reportedNow = 0.0
    public var clockTime: Double { lock.withLock { reportedNow } }

    // The render thread's own.
    private var now = 0.0
    private var last: Double?
    private var rate: Float?
    /// Each crewmate's light as it eases toward the lit project (`PhoneFocusLight`), and when it last moved, on the
    /// display's clock: the light eases in real time, even while an open summary holds the scene's clock.
    private var lights: [String: Double] = [:]
    private var lightAt: Double?
    private var lightMoving = false
    private let cache = CharacterPainter.Cache()
    /// Built on the render thread at its first frame, since compiling the shaders takes a moment the main thread should not wait.
    private var gpu: ScenePenGPU?
    private var built: MTLDevice?
    private var queue: MTLCommandQueue?
    private let batch = PenBatch()
    /// Each frame in flight keeps its own buffers until the graphics chip has drawn it.
    private let slots = (0..<PhoneSceneRenderer.buffers).map { _ in ScenePenGPU.Slot() }
    private var next = 0
    private let inFlight = DispatchSemaphore(value: PhoneSceneRenderer.buffers)
    private static let buffers = 3

    #if canImport(AppKit)
    private final class DisplayLinkBox: @unchecked Sendable {
        let link: CADisplayLink
        init(_ link: CADisplayLink) { self.link = link }
    }
    #endif

    public override init() {
        super.init()
    }

    // MARK: main thread

    /// Starts the render thread for this surface's layer. The motion lives on with the renderer across surfaces.
    @MainActor public func attach(_ layer: CAMetalLayer) {
        let device = MTLCreateSystemDefaultDevice()
        layer.device = device
        layer.pixelFormat = ScenePenGPU.pixelFormat
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.colorspace = PenColor.space
        layer.maximumDrawableCount = PhoneSceneRenderer.buffers
        // INF-3851: the screen's full rate, up to 120, or 30 while Low Power Mode is on (`PhoneSceneRate`).
        #if canImport(UIKit)
        let screen = (layer.delegate as? UIView)?.window?.screen.maximumFramesPerSecond ?? UIScreen.main.maximumFramesPerSecond
        let generation = lock.withLock { () -> Int in
            self.generation += 1
            return self.generation
        }
        let thread = Thread { [self] in run(generation) }
        thread.name = "crew-scene-render"
        thread.qualityOfService = .userInteractive
        lock.withLock {
            self.layer = layer; self.device = device
            self.thread = thread; screenRate = screen
        }
        thread.start()
        #elseif canImport(AppKit)
        let view = layer.delegate as? NSView
        let screen = view?.window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 60
        let (generation, previousThread) = lock.withLock { () -> (Int, Thread?) in
            self.generation += 1
            let previous = self.thread
            self.thread = nil
            return (self.generation, previous)
        }
        if let previousThread {
            perform(#selector(resume), on: previousThread, with: nil, waitUntilDone: false)
        }
        let tick = Tick(self, generation: generation)
        let selector = #selector(Tick.tick(_:))
        let targetScreen = view?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let link = targetScreen?.displayLink(target: tick, selector: selector)
        let box = link.map(DisplayLinkBox.init)
        guard let box else {
            lock.withLock {
                self.layer = layer; self.device = device
                self.thread = nil; screenRate = screen
            }
            return
        }
        let thread = Thread { [self] in run(generation, tick: tick, linkBox: box) }
        thread.name = "crew-scene-render"
        thread.qualityOfService = .userInteractive
        lock.withLock {
            self.layer = layer; self.device = device
            self.thread = thread; screenRate = screen
        }
        thread.start()
        #endif
    }

    @MainActor public func detach() {
        let thread = lock.withLock { () -> Thread? in
            generation += 1; layer = nil
            defer { self.thread = nil }
            return self.thread
        }
        // Wakes the thread's run loop, which then sees its surface gone and ends.
        guard let thread else { return }
        perform(#selector(resume), on: thread, with: nil, waitUntilDone: false)
    }

    @MainActor public func update(_ input: Input) {
        lock.withLock { self.input = input }
        wake()
    }

    /// The scroller's offset, straight from its geometry change, never through a SwiftUI update.
    @MainActor public func pan(to point: CGPoint) {
        let changed = lock.withLock { () -> Bool in
            defer { pan = point }
            return pan != point
        }
        if changed { wake() }
    }

    @MainActor public func layout(size: CGSize, scale: CGFloat) {
        lock.withLock { self.size = size; self.scale = scale }
        wake()
    }

    @MainActor public func updateScreenRate(_ rate: Int) {
        let clamped = max(1, rate)
        let changed = lock.withLock { () -> Bool in
            defer { screenRate = clamped }
            return screenRate != clamped
        }
        if changed { wake() }
    }

    /// A stopped clock still draws once for each change of its inputs.
    private func wake() {
        guard let thread = lock.withLock({ self.thread }) else { return }
        perform(#selector(resume), on: thread, with: nil, waitUntilDone: false)
    }

    // MARK: render thread

    private func current(_ generation: Int) -> Bool { lock.withLock { self.generation == generation } }

    #if canImport(UIKit)
    private func run(_ generation: Int) {
        let tick = Tick(self, generation: generation)
        let link = CADisplayLink(target: tick, selector: #selector(Tick.tick(_:)))
        rate = nil
        pace(link)
        link.add(to: .current, forMode: .default)
        Thread.current.threadDictionary[Self.linkKey] = link
        while current(generation) {
            _ = RunLoop.current.run(mode: .default, before: .distantFuture)
        }
        link.invalidate()
        Thread.current.threadDictionary.removeObject(forKey: Self.linkKey)
    }
    #elseif canImport(AppKit)
    private func run(_ generation: Int, tick: Tick, linkBox: DisplayLinkBox) {
        let link = linkBox.link
        _ = tick
        rate = nil
        pace(link)
        link.add(to: .current, forMode: .default)
        Thread.current.threadDictionary[Self.linkKey] = link
        while current(generation) {
            _ = RunLoop.current.run(mode: .default, before: .distantFuture)
        }
        link.invalidate()
        Thread.current.threadDictionary.removeObject(forKey: Self.linkKey)
    }
    #endif
    private static let linkKey = "crew-scene-link"

    /// Runs on the render thread, whose own display link it starts again.
    @objc private func resume() { (Thread.current.threadDictionary[Self.linkKey] as? CADisplayLink)?.isPaused = false }

    /// A display link retains its target, so the renderer is reached weakly.
    private final class Tick: NSObject, @unchecked Sendable {
        weak var renderer: PhoneSceneRenderer?
        let generation: Int
        init(_ renderer: PhoneSceneRenderer, generation: Int) { self.renderer = renderer; self.generation = generation }
        @objc func tick(_ link: CADisplayLink) {
            guard let renderer, renderer.current(generation) else { link.isPaused = true; return }
            renderer.frame(link)
        }
    }

    private func frame(_ link: CADisplayLink) {
        let (input, pan, size, scale, layer, device) = lock.withLock { (self.input, self.pan, self.size, self.scale, self.layer, self.device) }
        guard let input, let layer else { link.isPaused = true; return }
        if let device, built !== device {
            // A device whose shaders fail to build draws nothing, as one with no device did, and is not tried again.
            built = device; gpu = ScenePenGPU(device: device); queue = gpu?.device.makeCommandQueue()
        }
        pace(link)
        // The clock advances by elapsed time and excludes time stopped, as the main-thread clock did.
        if input.running {
            if let last { now += max(0, link.timestamp - last) }
            last = link.timestamp
            lock.withLock { reportedNow = now }
        } else {
            last = nil
        }
        let lightElapsed = lightAt.map { max(0, link.timestamp - $0) } ?? 0
        lightAt = link.timestamp
        draw(input, pan: pan, size: size, scale: scale, lightElapsed: lightElapsed, into: layer)
        // A stopped clock draws on only while the light still eases.
        if !input.running && !lightMoving { link.isPaused = true; lightAt = nil }
    }

    private func pace(_ link: CADisplayLink) {
        let screen = lock.withLock { screenRate }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let wanted = PhoneSceneRate.rate(lowPower: lowPower, screen: screen)
        guard wanted != rate else { return }
        rate = wanted
        link.preferredFrameRateRange = PhoneSceneRate.range(lowPower: lowPower, screen: screen)
    }

    private func draw(_ input: Input, pan: CGPoint, size: CGSize, scale: CGFloat, lightElapsed: Double, into layer: CAMetalLayer) {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0, let queue, let gpu else { return }
        if layer.drawableSize != CGSize(width: width, height: height) {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer.drawableSize = CGSize(width: width, height: height)
            CATransaction.commit()
        }
        // The painters draw top down in points, as a Canvas does, into the batch rather than into pixels.
        batch.reset(width: width, height: height, scale: scale)
        var pen = ScenePen(batch)
        pen.translateBy(x: input.offset.width - pan.x, y: input.offset.height - pan.y)
        paint(input, lightElapsed: lightElapsed, in: &pen)
        inFlight.wait()
        guard let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer() else { inFlight.signal(); return }
        next = (next + 1) % slots.count
        gpu.encode(batch, into: drawable.texture, slot: slots[next], commands: commands)
        commands.addCompletedHandler { [inFlight] _ in inFlight.signal() }
        commands.present(drawable)
        commands.commit()
    }

    /// The scene as the Canvas drew it: the warp's backdrop, the supernova's blast and a meteor fidget's sky, the crew, the first mate,
    /// a storm's nearest streaks, then the selection and brackets.
    public func paint(_ input: Input, lightElapsed: Double, in pen: inout ScenePen) {
        #if DEBUG
        let started = ProcessInfo.processInfo.systemUptime
        #endif
        let roster = input.roster, still = input.still, now = still ? 0 : self.now
        let pose = still ? CharacterPose.still(input.state, folding: input.fold.folding, at: 0)
            : character.advance(to: now, state: input.state, fold: input.fold, stormHome: cache.stormHome)
        // A warp takes the home crew along (CharacterWarp), as the first mate's 280-point drawing plays it.
        let frame = lit(crew.frame(roster: roster, now: now, settled: still, warp: CharacterWarp.frame(pose, coreR: 280 * 0.27),
                                   supernova: CharacterSupernova.frame(pose, coreR: 280 * 0.27),
                                   meteors: CharacterMeteors.frame(pose, coreR: 280 * 0.27, home: cache.stormHome)),
                        project: input.lit, byComputer: input.litComputer, elapsed: lightElapsed, duration: still ? 0 : PhoneTheme.surfaceSeconds)
        let palette = input.palette
        // A warp's wormhole and stars lie behind every crewmate and the first mate.
        if let warp = crew.warp {
            CharacterWarp.drawBackdrop(warp, at: CGPoint(x: roster.homeX, y: roster.height / 2), riders: crew.riders,
                                       scale: PhoneSceneRoster.ringScale, palette: palette, in: &pen)
        }
        // A supernova's blast lies behind them too, reaching through the crew's orbits.
        if let supernova = crew.supernova {
            CharacterSupernova.drawBlast(supernova, at: CGPoint(x: roster.homeX, y: roster.height / 2), scale: PhoneSceneRoster.ringScale, palette: palette, in: &pen)
        }
        // A meteor fidget's sky lies behind them too; only the storm's nearest streaks pass in front, after the first mate.
        let meteors = crew.meteors
        if let meteors {
            CharacterMeteors.drawSky(meteors, at: CGPoint(x: roster.homeX, y: roster.height / 2), scale: PhoneSceneRoster.ringScale, palette: palette, near: false, in: &pen)
        }
        PhoneCrewPainter.draw(frame, roster: roster, now: now, still: still, in: &pen, palette: palette)
        var firstmate = pen
        firstmate.translateBy(x: roster.homeX - 140, y: roster.height / 2 - 140)
        CharacterPainter.draw(pose, in: &firstmate, size: CGSize(width: 280, height: 280), cache: cache, palette: palette, source: input.source)
        if let meteors {
            CharacterMeteors.drawSky(meteors, at: CGPoint(x: roster.homeX, y: roster.height / 2), scale: PhoneSceneRoster.ringScale, palette: palette, near: true, in: &pen)
        }
        PhoneCrewPainter.drawMarks(frame, selection: input.selection, bracketed: input.bracketed, in: &pen, palette: palette)
        #if DEBUG
        // The scene scope excludes the nested first mate's separate character reading.
        CharacterFrameMetrics.shared.record(start: started, source: input.source, mode: pose.mode.rawValue, heat: pose.heat, rotation: pose.a, drawing: .scene)
        #endif
    }
}

extension PhoneSceneRenderer {
    /// The frame with each crewmate's light eased toward the lit project and folded into its alpha; nothing moves.
    fileprivate func lit(_ frame: PhoneSceneMotion.Frame, project: String?, byComputer: Bool, elapsed: Double, duration: Double) -> PhoneSceneMotion.Frame {
        let key = { (task: PhoneTask) in byComputer ? PhoneSceneRoster.computerID(task) : task.projectId }
        lightMoving = PhoneFocusLight.step(frame.glyphs.map { ($0.task.id, key($0.task)) }, lit: project, state: &lights,
                                           elapsed: elapsed, duration: duration)
        guard lights.values.contains(where: { $0 != 1 }) else { return frame }
        var drawn = frame
        for i in drawn.glyphs.indices { drawn.glyphs[i].alpha *= lights[drawn.glyphs[i].task.id] ?? 1 }
        return drawn
    }
}

#if canImport(UIKit)
/// The scene's surface: a Metal layer the render thread fills. It takes no touches and holds no accessibility;
/// `PhoneSceneTouches` answers both in the scroller's content.
public final class PhoneSceneSurfaceView: UIView {
    public override class var layerClass: AnyClass { CAMetalLayer.self }
    public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    public var renderer: PhoneSceneRenderer?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false; isOpaque = false; backgroundColor = .clear
        accessibilityElementsHidden = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        renderer?.layout(size: bounds.size, scale: window?.screen.scale ?? traitCollection.displayScale)
    }
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        metalLayer.contentsScale = window?.screen.scale ?? traitCollection.displayScale
        setNeedsLayout()
    }
}
#elseif canImport(AppKit)
public final class PhoneSceneSurfaceView: NSView {
    public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    public var renderer: PhoneSceneRenderer?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private weak var attachedScreen: NSScreen?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    public override func makeBackingLayer() -> CALayer { CAMetalLayer() }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override func isAccessibilityElement() -> Bool { false }

    public override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        renderer?.layout(size: bounds.size, scale: scale)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let window {
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowScreenOrBackingChanged() }
            })
            observers.append(center.addObserver(forName: NSWindow.didChangeBackingPropertiesNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowScreenOrBackingChanged() }
            })
        }
        windowScreenOrBackingChanged()
        needsLayout = true
    }

    private func windowScreenOrBackingChanged() {
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        renderer?.layout(size: bounds.size, scale: scale)
        guard let currentWindow = window else {
            attachedScreen = nil
            return
        }
        if let screen = currentWindow.screen, attachedScreen !== screen {
            attachedScreen = screen
            renderer?.attach(metalLayer)
            renderer?.updateScreenRate(screen.maximumFramesPerSecond)
        } else if attachedScreen == nil {
            attachedScreen = currentWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
            renderer?.attach(metalLayer)
            if let rate = attachedScreen?.maximumFramesPerSecond {
                renderer?.updateScreenRate(rate)
            }
        } else if let rate = currentWindow.screen?.maximumFramesPerSecond {
            renderer?.updateScreenRate(rate)
        }
    }
}
#endif

/// INF-3462, the captain's "never clipped" and "it can sit underneath other elements": the crew scene's stage hands up
/// its frame and its drawing's inputs, and Home draws the scene from them as its bottom layer, across the whole window.
/// The bars, the messages, the message box, the sidebar and the keyboard draw over it, and nothing cuts it at the stage's
/// edge. The stage keeps its touch, so tapping a crewmate, panning and crew browsing stay in the middle space. With a card
/// up the stage leaves Home, its frame with it, and nothing is drawn.
public struct PhoneSceneBackdrop: Sendable {
    public let stage: Anchor<CGRect>
    public let renderer: PhoneSceneRenderer
    public let roster: PhoneSceneRoster
    public let state: PhoneCharacter.State
    public let fold: CharacterFold
    public let still: Bool
    public let running: Bool
    /// Where the scroller has panned the scene, measured from the stage's corner.
    public let offset: CGSize
    public let selection: String?
    public let bracketed: (task: String, computer: String)?
    public var lit: String? = nil
    public var litComputer = false

    public init(
        stage: Anchor<CGRect>,
        renderer: PhoneSceneRenderer,
        roster: PhoneSceneRoster,
        state: PhoneCharacter.State,
        fold: CharacterFold = CharacterFold(),
        still: Bool,
        running: Bool,
        offset: CGSize,
        selection: String? = nil,
        bracketed: (task: String, computer: String)? = nil,
        lit: String? = nil,
        litComputer: Bool = false
    ) {
        self.stage = stage; self.renderer = renderer; self.roster = roster; self.state = state
        self.fold = fold; self.still = still; self.running = running; self.offset = offset
        self.selection = selection; self.bracketed = bracketed; self.lit = lit; self.litComputer = litComputer
    }

    public struct Key: PreferenceKey {
        public static let defaultValue: PhoneSceneBackdrop? = nil
        public static func reduce(value: inout PhoneSceneBackdrop?, nextValue: () -> PhoneSceneBackdrop?) { value = value ?? nextValue() }
    }
}

extension View {
    /// Draws the crew scene a stage inside this view hands up, under this view and across the whole window.
    public func phoneSceneBackdrop() -> some View {
        backgroundPreferenceValue(PhoneSceneBackdrop.Key.self) { backdrop in
            GeometryReader { window in
                if let backdrop {
                    // The stage's corner in the window's space, so the scene sits where the stage shows it.
                    let stage = window[backdrop.stage]
                    PhoneSceneSurface(renderer: backdrop.renderer, roster: backdrop.roster, state: backdrop.state, fold: backdrop.fold,
                                      still: backdrop.still, running: backdrop.running,
                                      offset: CGSize(width: backdrop.offset.width + stage.minX, height: backdrop.offset.height + stage.minY),
                                      selection: backdrop.selection, bracketed: backdrop.bracketed, lit: backdrop.lit,
                                      litComputer: backdrop.litComputer)
                        // One surface per renderer: a new scene attaches its own drawing rather than borrowing the last one's.
                        .id(ObjectIdentifier(backdrop.renderer))
                }
            }
            .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Hands the scene's inputs to its renderer whenever SwiftUI updates them; nothing here runs per frame.
public struct PhoneSceneSurface {
    public let renderer: PhoneSceneRenderer
    public let roster: PhoneSceneRoster
    public let state: PhoneCharacter.State
    public var fold = CharacterFold()
    public let still: Bool
    public let running: Bool
    public var offset: CGSize = .zero
    public var selection: String?
    public var bracketed: (task: String, computer: String)?
    public var lit: String?
    public var litComputer = false

    public init(
        renderer: PhoneSceneRenderer,
        roster: PhoneSceneRoster,
        state: PhoneCharacter.State,
        fold: CharacterFold = CharacterFold(),
        still: Bool,
        running: Bool,
        offset: CGSize = .zero,
        selection: String? = nil,
        bracketed: (task: String, computer: String)? = nil,
        lit: String? = nil,
        litComputer: Bool = false
    ) {
        self.renderer = renderer; self.roster = roster; self.state = state; self.fold = fold
        self.still = still; self.running = running; self.offset = offset; self.selection = selection
        self.bracketed = bracketed; self.lit = lit; self.litComputer = litComputer
    }

    @MainActor private func sendUpdate(in environment: EnvironmentValues) {
        #if DEBUG
        let source = environment.characterEvidenceSource
        #else
        let source = ""
        #endif
        renderer.update(.init(roster: roster, state: state, fold: fold, still: still, running: running, offset: offset,
                              palette: CharacterPainter.Palette(environment), selection: selection, bracketed: bracketed, lit: lit,
                              litComputer: litComputer, source: source))
    }
}

#if canImport(UIKit)
extension PhoneSceneSurface: UIViewRepresentable {
    public func makeUIView(context: Context) -> PhoneSceneSurfaceView {
        let view = PhoneSceneSurfaceView()
        view.renderer = renderer
        renderer.attach(view.metalLayer)
        return view
    }

    public func updateUIView(_ view: PhoneSceneSurfaceView, context: Context) {
        sendUpdate(in: context.environment)
    }

    public static func dismantleUIView(_ view: PhoneSceneSurfaceView, coordinator: ()) {
        view.renderer?.detach()
        view.renderer = nil
    }
}
#elseif canImport(AppKit)
extension PhoneSceneSurface: NSViewRepresentable {
    public func makeNSView(context: Context) -> PhoneSceneSurfaceView {
        let view = PhoneSceneSurfaceView()
        view.renderer = renderer
        renderer.attach(view.metalLayer)
        return view
    }

    public func updateNSView(_ view: PhoneSceneSurfaceView, context: Context) {
        sendUpdate(in: context.environment)
    }

    public static func dismantleNSView(_ view: PhoneSceneSurfaceView, coordinator: ()) {
        view.renderer?.detach()
        view.renderer = nil
    }
}
#endif
