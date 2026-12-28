import AVFoundation
import SwiftUI

@main
struct DepthWireApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("DepthWire") {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)   // the window is designed dark; depth reads best on it
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

enum IsolateMode {
    case off
    case camera  // Vision person mask from the iPhone's color camera
    case depth   // the recorded empty room, subtracted from the LiDAR depth; works in the dark
}

/// Why the picture is empty although depth is arriving, so black never reads as "no signal".
enum EmptyReason: Equatable {
    case tooFar    // everything is beyond Farthest
    case tooNear   // everything is closer than Nearest
    case hidden    // the room is hidden and nobody is in view
}

/// Where the empty-room recording stands, for the button and its caption.
enum RoomState: Equatable {
    case none
    case countdown(Int)
    case recording(Int)   // percent
    case ready
}

/// What still has to happen before other apps can pick the DepthWire camera. macOS wants two
/// separate yeses: camera access for the app, and the camera extension in System Settings.
enum CameraSetup: Equatable {
    case checking
    case askingAccess      // macOS is showing its camera question
    case accessDenied
    case needsApproval     // the extension waits for a switch in System Settings
    case needsRestart
    case notStarted        // allowed, but macOS isn't running it
    case wrongFolder
    case failed(String)
    case ready

    /// Whether someone has to do something, rather than wait a moment.
    var needsAttention: Bool { self != .checking && self != .ready }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Closing the window quits, so clicking the Dock icon always starts a fresh session.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Settings that come back on the next launch.
private enum Saved {
    static let store = UserDefaults.standard
    static func double(_ key: String, _ fallback: Double) -> Double { store.object(forKey: key) as? Double ?? fallback }
    static func bool(_ key: String, _ fallback: Bool) -> Bool { store.object(forKey: key) as? Bool ?? fallback }
    static func string(_ key: String) -> String { store.string(forKey: key) ?? "" }
    static func customSize() -> (width: Int, height: Int)? {
        guard let size = store.array(forKey: "customSize") as? [Int], size.count == 2,
              CameraConstants.allowsCustom(width: size[0], height: size[1]) else { return nil }
        return (size[0], size[1])
    }
    static func sizeIndex() -> Int {
        let index = Int(double("sizeIndex", 0))
        if index == AppModel.customIndex, customSize() != nil { return index }
        return CameraConstants.sizes.indices.contains(index) ? index : 0
    }
}

final class AppModel: ObservableObject {
    @Published private(set) var extensionState = ExtensionInstaller.State.checking
    @Published private(set) var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    /// The virtual camera is running and taking frames.
    @Published private(set) var cameraReady = false
    /// The extension is installed but its camera hasn't shown up in a reasonable time.
    @Published private(set) var cameraOverdue = false
    @Published var phoneStatus = "Starting…"
    /// Whether depth is arriving from the phone, and over what.
    @Published var link = DepthReceiver.Link.searching
    /// The port on the phone that depth is coming from.
    @Published var phonePort: UInt16?
    /// What the virtual camera is sending to other apps.
    @Published var preview: CGImage?
    /// The phone's whole picture with what's being left out marked, for the corner view.
    @Published var rawPreview: CGImage?
    @Published var fps: Double = 0
    /// Size of the depth frames arriving from the phone (already rotated upright).
    @Published var incomingSize: (width: Int, height: Int)?
    /// Whether the phone is sending a person mask with its frames.
    @Published var hasPersonMask = false

    /// The whole range, which every launch starts with unless distances were saved on purpose.
    static let fullRange = (near: 0.0, far: 10.0)
    @Published var nearMeters = AppModel.fullRange.near { didSet { pushSettings() } }
    @Published var farMeters = AppModel.fullRange.far { didSet { pushSettings() } }
    @Published var autoRange = false { didSet { pushSettings() } }
    /// The distances saved with the Save button, used at the next launch; nil when none are.
    @Published private(set) var savedRange: (near: Double, far: Double)?
    var rangeIsSaved: Bool { savedRange.map { $0.near == nearMeters && $0.far == farMeters } ?? false }
    var rangeIsFull: Bool { nearMeters == Self.fullRange.near && farMeters == Self.fullRange.far }
    /// The range auto mode is currently using, for display.
    @Published var autoRangeMeters: (near: Float, far: Float)?
    @Published var palette = DepthRenderer.Palette(rawValue: Saved.string("palette")) ?? .grayscale { didSet { changed("palette", palette.rawValue) } }
    @Published var framing = DepthRenderer.Framing(rawValue: Saved.string("framing")) ?? .fill { didSet { changed("framing", framing.rawValue) } }
    @Published var cropZoom = Saved.double("cropZoom", 1) { didSet { changed("cropZoom", cropZoom) } }
    @Published var cropShiftX = Saved.double("cropShiftX", 0) { didSet { changed("cropShiftX", cropShiftX) } }
    @Published var cropShiftY = Saved.double("cropShiftY", 0) { didSet { changed("cropShiftY", cropShiftY) } }
    /// How much of each side of the picture is cut to black, 0…1.
    @Published var edgeLeft = Saved.double("edgeLeft", 0) { didSet { changed("edgeLeft", edgeLeft) } }
    @Published var edgeRight = Saved.double("edgeRight", 0) { didSet { changed("edgeRight", edgeRight) } }
    @Published var edgeTop = Saved.double("edgeTop", 0) { didSet { changed("edgeTop", edgeTop) } }
    @Published var edgeBottom = Saved.double("edgeBottom", 0) { didSet { changed("edgeBottom", edgeBottom) } }
    var edges: DepthRenderer.Edges {
        .init(left: Float(edgeLeft), right: Float(edgeRight), top: Float(edgeTop), bottom: Float(edgeBottom))
    }
    var isCropped: Bool { framing == .fit || cropZoom != 1 || cropShiftX != 0 || cropShiftY != 0 || !edges.isEmpty }
    @Published var flipX = Saved.bool("flipX", false) { didSet { changed("flipX", flipX) } }
    @Published var flipY = Saved.bool("flipY", false) { didSet { changed("flipY", flipY) } }
    /// Which of `CameraConstants.sizes` other apps get, or `customIndex`.
    @Published var sizeIndex = Saved.sizeIndex() { didSet { changed("sizeIndex", Double(sizeIndex)) } }
    static let customIndex = -1
    /// The last custom size that was set.
    @Published private(set) var customSize = Saved.customSize()
    var outputSize: (width: Int, height: Int) {
        if sizeIndex == Self.customIndex, let customSize { return customSize }
        let size = CameraConstants.sizes[max(sizeIndex, 0)]
        return (Int(size.width), Int(size.height))
    }
    /// Switches to a size of your own, with the picture filling it. The camera restarts to offer it.
    func setCustomSize(width: Int, height: Int) {
        guard CameraConstants.allowsCustom(width: width, height: height) else { return }
        if let same = CameraConstants.sizes.firstIndex(where: { Int($0.width) == width && Int($0.height) == height }) {
            sizeIndex = same   // one it already has
        } else {
            Saved.store.set([width, height], forKey: "customSize")
            customSize = (width, height)
            sizeIndex = Self.customIndex
        }
        framing = .fill
        if cropZoom < 1 { cropZoom = 1 }
    }
    /// Show the phone's whole picture in the corner while setting up.
    @Published var showOverview = Saved.bool("showOverview", true) { didSet { changed("showOverview", showOverview) } }
    /// Show only what isn't part of the recorded empty room. Off at every launch: there is no
    /// recorded room until this run calibrates.
    @Published var hideRoom = false { didSet { pushSettings() } }
    /// Find people with the phone's color camera instead of the recorded room. Needs light.
    @Published var peopleFromCamera = Saved.bool("peopleFromCamera", false) { didSet { changed("peopleFromCamera", peopleFromCamera) } }
    @Published var playerColors = Saved.bool("playerColors", false) { didSet { changed("playerColors", playerColors) } }
    @Published var thresholdCentimeters = Saved.double("threshold", 3) { didSet { changed("threshold", thresholdCentimeters) } }
    @Published var adaptBackground = Saved.bool("adapt", false) { didSet { changed("adapt", adaptBackground) } }
    @Published var minConfidence = DepthPreprocessor.ConfidenceLevel(rawValue: Int(Saved.double("confidence", 0))) ?? .all { didSet { changed("confidence", Double(minConfidence.rawValue)) } }
    @Published var smoothing = Saved.double("smoothing", 0) { didSet { changed("smoothing", smoothing) } }
    @Published var roomState = RoomState.none
    /// How many times the empty room has been recorded since the last reset: 1 after
    /// Calibrate, one more for every Refine.
    @Published var calibrations = 0
    /// The recording in progress adds to a room already recorded, instead of being the first.
    @Published var refining = false
    @Published var emptyReason: EmptyReason?
    @Published var crop = CropSettings.load() { didSet { crop.save(); pushSettings() } }
    /// A sample of what the phone sees, in room feet, for the crop-box plots.
    @Published var cropPoints = [SIMD3<Float>]()
    /// The phone's own tilt reading, when its app sends one; the tilt slider is then unused.
    @Published var phoneTilt: Double?
    @Published var playerCount = 0
    /// The phone is being held upright. DepthWire works in landscape, so the window says to turn it.
    @Published var phoneUpright = false
    /// When depth started arriving, for the running time; nil while there is none.
    @Published var receivingSince: Date?
    /// When depth last stopped, and how long it had been running until then.
    @Published var lostSince: Date?
    @Published var lastRun: TimeInterval?

    var cameraSetup: CameraSetup {
        if cameraReady { return .ready }
        switch cameraAccess {
        case .notDetermined: return .askingAccess
        case .denied, .restricted: return .accessDenied
        default: break
        }
        switch extensionState {
        case .checking: return .checking
        case .needsApproval: return .needsApproval
        case .needsRestart: return .needsRestart
        case .wrongFolder: return .wrongFolder
        case .failed(let reason): return .failed(reason)
        case .installed: return cameraOverdue ? .notStarted : .checking
        }
    }

    private let installer = ExtensionInstaller()
    private var cameraTimer: Timer?
    private var installedAt: Date?
    private var isLooking = false
    private let receiver = DepthReceiver()

    // Used only on receiver.queue.
    private let renderer = DepthRenderer()
    private let segmenter = DepthSegmenter()
    private let preprocessor = DepthPreprocessor()
    private let autoRanger = AutoRange()
    private let depthCrop = DepthCrop()
    private var queueAutoRange = false
    private var queueIsolate: IsolateMode = .off
    private var queueOverview = true
    private var lastEmptyReason: EmptyReason?
    private var emptyStreak = 0
    private var lastBackgroundState = DepthSegmenter.BackgroundState.none
    private let sink = VirtualCameraSink()
    private var lastSinkAttempt: CFAbsoluteTime = 0
    private var lastPreview: CFAbsoluteTime = 0
    private var frameCount = 0
    private var fpsWindowStart = CFAbsoluteTimeGetCurrent()

    /// Where earlier versions kept the recorded room between launches. Nothing is kept now: a
    /// calibration belongs to one run, because the phone or the room may have moved since.
    private static let oldRoomFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DepthWire", isDirectory: true).appendingPathComponent("empty-room.bin")

    init() {
        loadRange()
        installer.onState = { [weak self] state in
            self?.extensionState = state
            self?.installedAt = state == .installed ? Date() : nil
            self?.cameraOverdue = false
        }
        receiver.onStatus = { [weak self] text in
            DispatchQueue.main.async { self?.phoneStatus = text }
        }
        receiver.onPort = { [weak self] port in
            DispatchQueue.main.async { self?.phonePort = port }
        }
        receiver.onLink = { [weak self] link in
            DispatchQueue.main.async {
                guard let self else { return }
                self.link = link
                switch link {
                case .receiving:
                    if self.receivingSince == nil { self.receivingSince = Date() }
                    self.lostSince = nil
                case .searching:
                    self.fps = 0
                    self.phoneUpright = false
                    if let since = self.receivingSince {
                        self.lastRun = Date().timeIntervalSince(since)
                        self.lostSince = Date()
                    }
                    self.receivingSince = nil
                case .connecting:
                    break
                }
            }
        }
        receiver.onFrame = { [weak self] frame in self?.handleFrame(frame) }

        // Reading the camera list from CoreMediaIO needs camera permission. The extension is asked
        // for after that's answered, so macOS shows one question at a time.
        AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
            DispatchQueue.main.async {
                self?.installer.activate()
                self?.checkCamera()
            }
        }
        cameraTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.checkCamera() }
        try? FileManager.default.removeItem(at: Self.oldRoomFile)
        pushSettings()
    }

    /// Notices by itself when the camera gets allowed, with or without a phone connected.
    private func checkCamera() {
        let access = AVCaptureDevice.authorizationStatus(for: .video)
        if access != cameraAccess { cameraAccess = access }
        if !cameraReady, let installedAt, !cameraOverdue, Date().timeIntervalSince(installedAt) > 8 { cameraOverdue = true }
        guard access == .authorized else { return }
        receiver.queue.async { [weak self] in self?.connectSinkIfNeeded() }
    }

    /// Starts looking for the phone. macOS asks about the local network at that moment, so this
    /// waits until the camera is done or you move on from it.
    func lookForPhone() {
        guard !isLooking else { return }
        isLooking = true
        receiver.start()
    }

    /// Counts down so you can step out of view, then records the empty room.
    func recordEmptyRoom() {
        if case .countdown = roomState { return }
        if case .recording = roomState { return }
        refining = roomState == .ready
        // long enough to walk out of a room, not just lean out of the picture
        let seconds = 5
        for remaining in (1...seconds).reversed() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(seconds - remaining)) {
                self.roomState = .countdown(remaining)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(seconds)) {
            self.roomState = .recording(0)
            self.receiver.queue.async { self.segmenter.beginBackgroundCapture() }
        }
    }

    /// Forgets the recorded empty room and shows everything again.
    func clearEmptyRoom() {
        hideRoom = false
        calibrations = 0
        // say so straight away: waiting for the next frame left it reading "Calibrated" with no phone connected
        roomState = .none
        receiver.queue.async { [self] in
            segmenter.clearBackground()
            lastBackgroundState = .none
        }
    }

    /// Keeps the current distances for the next launch.
    func saveRange() {
        Saved.store.set([nearMeters, farMeters], forKey: "savedRange")
        savedRange = (nearMeters, farMeters)
    }

    /// Back to the whole range, now and at the next launch.
    func resetRange() {
        Saved.store.removeObject(forKey: "savedRange")
        savedRange = nil
        nearMeters = Self.fullRange.near; farMeters = Self.fullRange.far
    }

    private func loadRange() {
        // older versions saved every move of the sliders
        for key in ["near", "far", "autoRange"] { Saved.store.removeObject(forKey: key) }
        guard let range = Saved.store.array(forKey: "savedRange") as? [Double], range.count == 2 else { return }
        savedRange = (range[0], range[1])
        nearMeters = range[0]; farMeters = range[1]
    }

    /// Every setting back to how the app first opens. This run's calibration is kept.
    func resetToDefaults() {
        resetRange(); autoRange = false
        palette = .grayscale; showOverview = true
        resetFrame()
        flipX = false; flipY = false; sizeIndex = 0
        hideRoom = false; peopleFromCamera = false; playerColors = false
        thresholdCentimeters = 3; adaptBackground = false
        minConfidence = .all; smoothing = 0
        crop = CropSettings()
    }

    /// The picture fills the frame again, with nothing cut off its sides.
    func resetFrame() {
        framing = .fill; cropZoom = 1; cropShiftX = 0; cropShiftY = 0
        edgeLeft = 0; edgeRight = 0; edgeTop = 0; edgeBottom = 0
    }

    func reinstallExtension() { installer.activate() }
    func removeExtension() { installer.deactivate() }

    private func changed(_ key: String, _ value: Any) {
        Saved.store.set(value, forKey: key)
        pushSettings()
    }

    private func pushSettings() {
        let near = Float(nearMeters), far = Float(farMeters), palette = palette, framing = framing
        let autoRange = autoRange
        let isolate: IsolateMode = !hideRoom ? .off : peopleFromCamera ? .camera : .depth
        let playerColors = playerColors, threshold = Int(thresholdCentimeters * 10)
        let adapt = adaptBackground, minConfidence = minConfidence, smoothing = Float(smoothing)
        let crop = crop
        let zoom = Float(cropZoom), shiftX = Float(cropShiftX), shiftY = Float(cropShiftY), overview = showOverview
        let flipX = flipX, flipY = flipY, size = outputSize, edges = edges
        receiver.queue.async { [self] in
            renderer.flipX = flipX; renderer.flipY = flipY; renderer.outputSize = size; renderer.edges = edges
            renderer.cropZoom = zoom; renderer.cropShiftX = shiftX; renderer.cropShiftY = shiftY
            queueOverview = overview
            queueIsolate = isolate
            queueAutoRange = autoRange
            segmenter.thresholdMillimeters = threshold
            segmenter.adaptBackground = adapt
            preprocessor.minConfidence = minConfidence
            preprocessor.smoothing = smoothing
            depthCrop.settings = crop
            // with the box on, the colors stretch across just the box
            renderer.nearMeters = crop.enabled ? Float(crop.nearFeet * 0.3048) : near
            renderer.farMeters = crop.enabled ? Float(crop.farFeet * 0.3048) : far
            renderer.framing = framing
            renderer.playerColors = playerColors
            if renderer.palette != palette { renderer.palette = palette }
        }
    }

    // MARK: receiver.queue

    private func connectSinkIfNeeded() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastSinkAttempt > 0.9 else { return }
        lastSinkAttempt = now
        if sink.isConnected, !sink.checkStillThere() {
            // restarting for a new size takes a moment; give it that before saying something is wrong
            DispatchQueue.main.async {
                self.cameraReady = false
                self.cameraOverdue = false
                if self.installedAt != nil { self.installedAt = Date() }
            }
        }
        guard !sink.isConnected else { return }
        let connected = sink.connect()
        if connected { DispatchQueue.main.async { self.cameraReady = true; self.lookForPhone() } }
    }

    private func handleFrame(_ frame: DepthReceiver.Frame) {
        connectSinkIfNeeded()

        let width = frame.width, height = frame.height, mask = frame.personMask, upright = frame.isUpright
        let filtered = preprocessor.process(depth: frame.depth, confidence: frame.confidence,
                                            width: width, height: height)

        let now = CFAbsoluteTimeGetCurrent()
        let wantsPreview = now - lastPreview > 1.0 / 20
        let (millimeters, points) = depthCrop.apply(filtered, width: width, height: height, camera: frame.camera,
                                                    wantsPoints: wantsPreview)
        let measuredTilt = depthCrop.measuredTiltDegrees
        var recording = false
        if case .capturing = segmenter.backgroundState { recording = true }
        let labels: [UInt8]?
        switch queueIsolate {
        case .depth:
            labels = segmenter.process(millimeters, width: width, height: height)
        case .camera:
            labels = mask.map { $0.map { $0 >= 128 ? 1 : 0 } }
            if recording { _ = segmenter.process(millimeters, width: width, height: height) }
        case .off:
            labels = nil
            // a recording has to be fed frames even while the room isn't being hidden
            if recording { _ = segmenter.process(millimeters, width: width, height: height) }
        }
        if segmenter.backgroundState != lastBackgroundState {
            let finished = recording && { if case .ready = segmenter.backgroundState { return true }; return false }()
            lastBackgroundState = segmenter.backgroundState
            let state: RoomState
            switch lastBackgroundState {
            case .none: state = .none
            case .capturing(let progress): state = .recording(Int(progress * 100))
            case .ready: state = .ready
            }
            DispatchQueue.main.async {
                self.roomState = state
                // a fresh recording is there to be used
                if finished { self.calibrations += 1; self.peopleFromCamera = false; self.hideRoom = true }
            }
        }

        if queueAutoRange && !depthCrop.settings.enabled {
            autoRanger.update(millimeters: millimeters, labels: labels)
            renderer.nearMeters = autoRanger.nearMeters
            renderer.farMeters = autoRanger.farMeters
        }
        let autoRangeMeters = queueAutoRange ? (autoRanger.nearMeters, autoRanger.farMeters) : nil

        // Is anything actually being shown? Sampled, and held for half a second so it doesn't flicker.
        var emptyChanged: EmptyReason??
        if wantsPreview {
            let near = UInt16(max(0, min(65535, renderer.nearMeters * 1000))), far = UInt16(max(0, min(65535, renderer.farMeters * 1000)))
            var valid = 0, inRange = 0, beyond = 0, shown = 0
            millimeters.withUnsafeBytes { raw in
                let depth = raw.bindMemory(to: UInt16.self)
                var i = 0
                while i < width * height {
                    let mm = UInt16(littleEndian: depth[i])
                    if mm > 0 {
                        valid += 1
                        if mm > far { beyond += 1 } else if mm >= near {
                            inRange += 1
                            if labels == nil || labels![i] != 0 { shown += 1 }
                        }
                    }
                    i += 4
                }
            }
            var reason: EmptyReason?
            if valid > width * height / 80 {              // the phone is seeing something
                if inRange * 50 < valid { reason = beyond * 2 >= valid - inRange ? .tooFar : .tooNear }
                else if labels != nil, shown * 200 < valid { reason = .hidden }
            }
            emptyStreak = reason == lastEmptyReason ? emptyStreak + 1 : 0
            lastEmptyReason = reason
            if emptyStreak == 10 || (reason == nil && emptyStreak == 0) { emptyChanged = .some(reason) }
        }

        // the corner view: the phone's whole picture, with what's being left out marked
        var rawPreview: CGImage?
        if wantsPreview, queueOverview {
            rawPreview = renderer.overview(millimeters: millimeters, labels: labels, width: width, height: height)
        }
        let hiding = queueOverview
        let (pixelBuffer, preview) = renderer.render(millimeters: millimeters, labels: labels, width: width,
                                                     height: height, makePreview: wantsPreview)
        if let pixelBuffer { sink.enqueue(pixelBuffer) }

        frameCount += 1
        var fps: Double?
        if now - fpsWindowStart >= 1 {
            fps = Double(frameCount) / (now - fpsWindowStart)
            frameCount = 0
            fpsWindowStart = now
        }

        if wantsPreview || fps != nil {
            if wantsPreview { lastPreview = now }
            DispatchQueue.main.async {
                if let preview { self.preview = preview }
                if let emptyChanged, self.emptyReason != emptyChanged { self.emptyReason = emptyChanged }
                if wantsPreview {
                    self.cropPoints = points
                    if hiding { if let rawPreview { self.rawPreview = rawPreview } } else if self.rawPreview != nil { self.rawPreview = nil }
                }
                if self.phoneTilt.map({ Int($0.rounded()) }) != measuredTilt.map({ Int($0.rounded()) }) {
                    self.phoneTilt = measuredTilt
                }
                if let fps { self.fps = fps }
                if self.phoneUpright != upright { self.phoneUpright = upright }
                self.autoRangeMeters = autoRangeMeters
                if self.hasPersonMask != (mask != nil) { self.hasPersonMask = mask != nil }
                let players = labels.map { Set($0).subtracting([0]).count } ?? 0
                if self.playerCount != players { self.playerCount = players }
                if self.incomingSize?.width != width || self.incomingSize?.height != height {
                    self.incomingSize = (width, height)
                }
            }
        }
    }
}

/// The window: the depth picture on the left, and on the right a rail that walks through
/// setup once (Connect with the camera permission, Calibrate, Adjust) and then stays on one status card for the run.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    /// Setup runs at every launch, so every run starts with a fresh calibration.
    @State private var setupDone = false
    @AppStorage("lockControls") private var locked = false
    @State private var step = Step.connect
    @State private var showSettings = false
    @StateObject private var network = MacNetwork()
    @State private var openRow: Row?
    @State private var showCustomSize = false

    enum Step: Int, CaseIterable {
        case connect, calibrate, adjust
        var title: String { ["Connect", "Calibrate", "Adjust"][rawValue] }
        var symbol: String { ["iphone", "viewfinder", "slider.horizontal.3"][rawValue] }
    }

    enum Row: CaseIterable {
        case calibration, range, sensitivity, crop, output
        var title: String {
            switch self {
            case .calibration: return "Calibration"
            case .range: return "Range"
            case .sensitivity: return "Sensitivity"
            case .crop: return "Crop"
            case .output: return "Output"
            }
        }
        var symbol: String {
            switch self {
            case .calibration: return "viewfinder"
            case .range: return "ruler"
            case .sensitivity: return "dial.medium"
            case .crop: return "crop"
            case .output: return "rectangle.on.rectangle"
            }
        }
    }

    private static let rail = DWTone(fill: DW.paper, on: DW.ink)

    private var isReceiving: Bool { if case .receiving = model.link { return true }; return false }
    private var phoneName: String {
        switch model.link {
        case .receiving(let name, _), .connecting(let name): return name
        case .searching: return "–"
        }
    }
    private var connectionInUse: DWConnection.Use {
        if case .receiving(_, let via) = model.link { return via.contains("cable") ? .ethernet : .wifi }
        return .wifi
    }
    /// Whether anyone is there. Not how many: people close together count as one.
    private var personWord: String { model.playerCount > 0 ? "Person in view" : "Nobody in view" }
    private var isCalibrating: Bool {
        switch model.roomState {
        case .countdown, .recording: return true
        default: return false
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // the picture takes whatever room the window has, full screen included; the rail stays as it is
            GeometryReader { geo in pictureSide(height: geo.size.height) }.frame(minWidth: 840, maxWidth: .infinity)
            rail.frame(width: 440)
        }
        .frame(minWidth: 1280, maxWidth: .infinity)
        .frame(minHeight: 708, maxHeight: .infinity)
        .ignoresSafeArea()
        .sheet(isPresented: $showCustomSize) {
            CustomSizeSheet(current: model.outputSize) { model.setCustomSize(width: $0, height: $1) }
        }
        .onAppear {
            cameraChanged()
        }
        .onChange(of: model.cameraSetup) { _, _ in cameraChanged() }
        .onChange(of: step) { _, _ in model.lookForPhone() }
        .onChange(of: model.roomState) { old, new in
            // a calibration that just finished moves setup on by itself
            if case .recording = old, new == .ready, !setupDone, step == .calibrate { step = .adjust }
        }
    }

    /// Starts looking for the phone once macOS is done asking about the camera, so its questions
    /// come one at a time.
    private func cameraChanged() {
        switch model.cameraSetup {
        case .checking, .askingAccess: break
        default: model.lookForPhone()
        }
    }

    // MARK: the picture

    private func pictureSide(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DWLockup(color: Color(white: 0.72), fill: DW.ink)
                .padding(.leading, 78)
                .frame(height: 40)
            feed
                .frame(maxHeight: max(446, height - 262))   // leaves room for what's under it
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
            belowFeed.padding(24)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DW.ink)
    }

    /// Exactly what the virtual camera sends to other apps: the frame including any bars.
    @ViewBuilder private var feed: some View {
        ZStack {
            if let preview = model.preview, model.link != .searching {
                Image(decorative: preview, scale: 1).resizable()
            } else {
                Color.black.overlay {
                    VStack(spacing: 14) {
                        DWMark(height: 56, on: Color(white: 0.42), fill: .black)
                        Text("No depth from phone").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    }
                }
            }
        }
        .aspectRatio(CGFloat(model.outputSize.width) / CGFloat(model.outputSize.height), contentMode: .fit)
        .overlay { if isCalibrating { Color.black.opacity(0.45) } }
        .overlay { DWBrackets(color: isCalibrating ? DW.signal : .white).padding(10) }
        .overlay(alignment: .topLeading) {
            DWPill(text: "What other apps get · \(model.outputSize.width) × \(model.outputSize.height)").padding(22)
        }
        .overlay(alignment: .topTrailing) {
            if model.fps > 0 { DWPill(text: String(format: "%.0f fps", model.fps)).padding(22) }
        }
        .overlay(alignment: .bottomLeading) {
            if isReceiving {
                DWPill(text: model.hideRoom
                           ? personWord
                           : "\(phoneName) · \(connectionInUse == .ethernet ? "Ethernet" : "Wi-Fi")",
                       symbol: model.hideRoom ? nil : (connectionInUse == .ethernet ? "cable.connector" : "wifi"))
                    .padding(22)
            }
        }
        .overlay { emptyHint }
        .overlay { if model.phoneUpright, model.link != .searching { uprightWarning } }
        .overlay {
            if case .countdown(let n) = model.roomState {
                VStack(spacing: 10) {
                    Text("\(n)").font(.system(size: 150, weight: .bold)).foregroundStyle(.white)
                    DWPill(text: "Step out of view")
                }
            } else if case .recording(let percent) = model.roomState {
                DWPill(text: "\(model.refining ? "Refining" : "Recording") the empty room · \(percent)%")
            }
        }
        .overlay { if isCalibrating { Rectangle().strokeBorder(DW.signal, lineWidth: 3) } }
    }

    /// Covers the picture while the phone is held upright: that isn't a picture to build on.
    private var uprightWarning: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.portrait.rotate").font(.system(size: 40)).foregroundStyle(DW.signal)
            DWStateWord(text: "Turn the phone\nsideways", size: 40, color: .white, alignment: .center)
            Text("The phone is upright. DepthWire works in landscape.")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.8))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.82))
    }

    /// Says why the picture is black when depth is arriving, and offers the fix.
    @ViewBuilder private var emptyHint: some View {
        if !model.phoneUpright, model.roomState == .none || model.roomState == .ready, model.link != .searching, let reason = model.emptyReason {
            switch reason {
            case .tooFar, .tooNear:
                VStack(alignment: .leading, spacing: 10) {
                    Label("Nothing in range", systemImage: "ruler").font(.system(size: 17, weight: .bold))
                    Text(reason == .tooFar
                         ? String(format: "The phone is sending depth, but everything it sees is farther than Farthest (%.1f m).", model.farMeters)
                         : String(format: "The phone is sending depth, but everything it sees is nearer than Nearest (%.1f m).", model.nearMeters))
                        .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    Button("Show the whole room") { model.autoRange = false; model.nearMeters = AppModel.fullRange.near; model.farMeters = AppModel.fullRange.far }
                        .buttonStyle(DWButtonStyle(tone: .problem))
                }
                .foregroundStyle(.white)
                .padding(18).frame(maxWidth: 330, alignment: .leading)
                .background(.black.opacity(0.75))
                .overlay(Rectangle().strokeBorder(.white.opacity(0.35)))
            case .hidden:
                EmptyView()   // the pill at the bottom left already says nobody is in view
            }
        }
    }

    @ViewBuilder private var belowFeed: some View {
        HStack(alignment: .top, spacing: 20) {
            if model.showOverview, let raw = model.rawPreview, model.link != .searching {
                Image(decorative: raw, scale: 1).interpolation(.none).resizable()
                    .aspectRatio(CGFloat(raw.width) / CGFloat(raw.height), contentMode: .fit)
                    .frame(width: raw.width >= raw.height ? 200 : 112)
                    .overlay {
                        // the part other apps get
                        if model.isCropped || raw.width * model.outputSize.height != raw.height * model.outputSize.width {
                            GeometryReader { geo in
                                let r = DepthRenderer.keptPart(width: raw.width, height: raw.height, framing: model.framing, zoom: Float(model.cropZoom),
                                                               shiftX: Float(model.cropShiftX), shiftY: Float(model.cropShiftY), edges: model.edges,
                                                               flipX: model.flipX, flipY: model.flipY, output: model.outputSize)
                                Rectangle().strokeBorder(.white, lineWidth: 1.5)
                                    .frame(width: geo.size.width * r.width, height: geo.size.height * r.height)
                                    .offset(x: geo.size.width * r.minX, y: geo.size.height * r.minY)
                            }
                        }
                    }
            }
            VStack(alignment: .leading, spacing: 5) {
                if model.showOverview, model.rawPreview != nil, model.link != .searching {
                    DWLabel("Everything the phone sees", color: .white, opacity: 0.9)
                    Text("White outline: the part other apps get\nRed: too near · Blue: too far · Grey: hidden room")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                        .padding(.bottom, 14)
                }
                Text(!model.cameraReady ? cameraWords.title.replacingOccurrences(of: "\n", with: " ")
                     : model.link == .searching ? "Camera “\(CameraConstants.deviceName)” has no depth"
                     : "Camera “\(CameraConstants.deviceName)” is live")
                    .font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
                Text(!model.cameraReady ? "Other apps can't pick it yet."
                     : "Pick it as the camera in TouchDesigner or any app.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: the rail

    private var rail: some View {
        let tone = isCalibrating && !showSettings ? DWTone.active : Self.rail
        return VStack(alignment: .leading, spacing: 0) {
            if showSettings { settingsRail } else if setupDone && !isCalibrating { liveRail } else { setupRail(tone) }
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(tone.fill)
        .environment(\.colorScheme, .light)
        .tint(DW.ink)
    }

    private func head<Leading: View, Trailing: View>(_ tone: DWTone, @ViewBuilder leading: () -> Leading,
                                                    @ViewBuilder trailing: () -> Trailing) -> some View {
        VStack(spacing: 12) {
            HStack {
                leading()
                Spacer()
                trailing()
            }
            .frame(height: 32)
            DWRule(color: tone.on)
        }
    }

    private func stateBlock(_ tone: DWTone, symbol: String?, word: String, size: CGFloat = 52, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 22, weight: .regular)).foregroundStyle(tone.on)
                } else {
                    DWMark(height: 30, on: tone.on, fill: tone.fill)
                }
            }
            .frame(height: 30)
            DWStateWord(text: word, size: size, color: tone.on).padding(.top, 8)
            if let note {
                Text(note).font(.system(size: 14)).foregroundStyle(tone.on)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
        }
    }

    // MARK: setup

    @ViewBuilder private func setupRail(_ tone: DWTone) -> some View {
        head(tone) {
            HStack(spacing: -1) {
                ForEach(Step.allCases, id: \.self) { item in
                    Button { step = item } label: {
                        Label("\(item.rawValue + 1)  \(item.title)", systemImage: item.symbol)
                    }
                    .fixedSize()
                    .buttonStyle(DWButtonStyle(tone: tone, filled: item == step))
                    .disabled(isCalibrating)
                }
            }
        } trailing: { EmptyView() }
        Group {
            switch isCalibrating ? Step.calibrate : step {
            case .connect: connectStep(tone)
            case .calibrate: calibrateStep(tone)
            case .adjust: adjustStep(tone)
            }
        }
        .padding(.top, 14)
    }

    private struct CameraWords {
        let symbol: String, title: String, note: String
        var button: (title: String, action: () -> Void)?
    }

    private var cameraWords: CameraWords {
        switch model.cameraSetup {
        case .checking:
            return CameraWords(symbol: "video", title: "Starting\nthe camera", note: "This takes a few seconds.")
        case .askingAccess:
            return CameraWords(symbol: "video", title: "Allow\nthe camera",
                               note: "macOS is asking if DepthWire can use the camera. Click Allow.")
        case .accessDenied:
            return CameraWords(symbol: "video.slash", title: "Allow\nthe camera",
                               note: "Camera access is off. Turn on DepthWire in System Settings, then quit and reopen it.",
                               button: ("Open System Settings", { Self.openSettings(Self.cameraAccessSettings) }))
        case .needsApproval:
            return CameraWords(symbol: "video", title: "Allow\nthe camera",
                               note: "DepthWire adds a camera other apps can pick. Turn it on in System Settings, under \(Self.extensionPlace).",
                               button: ("Open System Settings", { Self.openSettings(Self.extensionSettings) }))
        case .needsRestart:
            return CameraWords(symbol: "arrow.clockwise", title: "Restart\nyour Mac",
                               note: "macOS needs a restart to finish adding the camera. Open DepthWire again afterwards.")
        case .notStarted:
            return CameraWords(symbol: "arrow.clockwise", title: "Reopen\nDepthWire",
                               note: "The camera is allowed, but DepthWire can't see it yet. If reopening doesn't help, restart your Mac.",
                               button: ("Reopen DepthWire", { Self.reopen() }))
        case .wrongFolder:
            return CameraWords(symbol: "folder", title: "Move to\nApplications",
                               note: "macOS only adds the camera when DepthWire is in the Applications folder. Quit, drag it there and open it again.",
                               button: ("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }))
        case .failed(let reason):
            return CameraWords(symbol: "video.slash", title: "Camera\nnot added", note: reason,
                               button: ("Try again", { model.reinstallExtension() }))
        case .ready:
            return CameraWords(symbol: "checkmark", title: "Camera\nallowed",
                               note: "Pick “\(CameraConstants.deviceName)” as the camera in TouchDesigner or any app.")
        }
    }

    /// macOS doesn't always tell an app that's already open about a camera that was just added.
    private static func reopen() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { app, _ in
            guard app != nil else { return }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private static let cameraAccessSettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
    // macOS 15 moved the switch out of Privacy & Security
    private static var extensionSettings: String {
        if #available(macOS 15, *) {
            return "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.system_extension.cmio.extension-point"
        }
        return "x-apple.systempreferences:com.apple.preference.security?Security"
    }
    private static var extensionPlace: String {
        if #available(macOS 15, *) { return "Camera Extensions" }
        return "Privacy & Security"
    }
    private static func openSettings(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    /// Camera permission, on the first page: one line when it's fine, what to do when it isn't.
    @ViewBuilder private func cameraLine(_ tone: DWTone) -> some View {
        let words = cameraWords
        if model.cameraReady {
            HStack(spacing: 10) {
                Image(systemName: "video").font(.system(size: 14, weight: .medium)).frame(width: 20)
                Text("Camera").font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 8)
                Text("Allowed").font(.system(size: 12))
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(tone.on)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .overlay(Rectangle().strokeBorder(tone.on, lineWidth: 1))
        } else {
            // black, so it's the first thing to deal with
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: words.symbol).font(.system(size: 14, weight: .medium)).frame(width: 20)
                    Text(words.title.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 14, weight: .semibold))
                }
                Text(words.note).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                if let button = words.button {
                    Button(button.title) { button.action() }.buttonStyle(DWButtonStyle(tone: .problem))
                }
            }
            .foregroundStyle(DWTone.problem.on)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DWTone.problem.fill)
        }
    }

    @ViewBuilder private func connectStep(_ tone: DWTone) -> some View {
        let word: String = switch model.link {
        case .searching: "No depth yet"
        case .connecting: "Waiting for depth"
        case .receiving: "Receiving depth"
        }
        DWStateWord(text: word, size: 44, color: tone.on)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                cameraLine(tone)
                ConnectionGuide(inUse: !isReceiving ? nil : connectionInUse == .ethernet ? .ethernet : .wifi,
                                phase: isReceiving ? .receiving : model.link == .searching ? .looking : .found,
                                phone: phoneName, port: model.phonePort, onWifi: network.onWifi, hasCable: network.hasCable)
                if !isReceiving, model.phoneStatus.hasPrefix("Bonjour") {
                    Text(model.phoneStatus).font(.system(size: 12, weight: .medium)).foregroundStyle(tone.on)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.top, 14)
        Button(isReceiving ? "Next" : "Waiting for iPhone…") { step = .calibrate }
            .buttonStyle(DWButtonStyle(tone: tone, filled: isReceiving, large: true))
            .disabled(!isReceiving)
            .padding(.top, 14)
    }

    @ViewBuilder private func calibrateStep(_ tone: DWTone) -> some View {
        switch model.roomState {
        case .countdown(let n):
            stateBlock(tone, symbol: "timer", word: model.refining ? "Refining" : "Calibrating",
                       note: "Step out of view. Recording the empty room in \(n) second\(n == 1 ? "" : "s").")
            Spacer(minLength: 16)
            DWHairline(color: tone.on)
            DWFact(label: "Recording", value: "Starts in \(n) s", tone: tone)
        case .recording(let percent):
            stateBlock(tone, symbol: "timer", word: model.refining ? "Refining" : "Calibrating",
                       note: model.refining
                           ? "Adding to the recorded room. Stay out of view until it's done."
                           : "Recording the empty room. Stay out of view until it's done.")
            Spacer(minLength: 16)
            DWHairline(color: tone.on)
            DWFact(label: "Recording", value: "\(percent)%", tone: tone)
        case .none, .ready:
            // All three actions are always here, so it is plain what exists; the ones that
            // don't apply yet are dimmed. Calibrate first, then Refine or Reset.
            let calibrated = model.roomState == .ready
            stateBlock(tone, symbol: calibrated ? "checkmark" : Self.calibrateSymbol,
                       word: calibrated ? "Calibrated" : "Calibrate",
                       note: calibrated
                           ? "The empty room is recorded and hidden. Only people show now."
                           : "Step out of view. DepthWire learns the empty room, then shows only people. Works in the dark.")
            Spacer(minLength: 16)
            if calibrated {
                DWHairline(color: tone.on)
                DWFact(label: "Recorded", value: calibrationCount, tone: tone)
            } else {
                DWHairline(color: tone.on)
                DWFact(label: "Connection", value: !isReceiving ? "–" : connectionInUse == .ethernet ? "Ethernet" : "Wi-Fi", tone: tone)
                DWFact(label: "Phone", value: phoneName, tone: tone)
            }
            Button { model.recordEmptyRoom() } label: {
                Label(calibrated ? "Calibrated" : "Calibrate", systemImage: calibrated ? "checkmark" : Self.calibrateSymbol)
            }
            .buttonStyle(DWButtonStyle(tone: tone, large: true))
            .keyboardShortcut(calibrated ? nil : .defaultAction)
            .disabled(calibrated || !isReceiving || model.phoneUpright)
            .padding(.top, 14)
            VStack(spacing: 0) {
                refineRow(tone).disabled(!calibrated)
                DWHairline(color: tone.on, opacity: 0.25)
                resetRow(tone).disabled(!calibrated)
            }
            .padding(.top, 8)
            Button { step = .adjust } label: {
                DWLabel(calibrated ? "Continue" : "Skip · show everything", color: tone.on)
            }
            .buttonStyle(DWTextButtonStyle(color: tone.on))
            .keyboardShortcut(calibrated ? .defaultAction : nil)
            .padding(.top, 10)
        }
    }

    // One picture for each thing you can do to a calibration, the same wherever it appears.
    private static let calibrateSymbol = "viewfinder"
    private static let refineSymbol = "plus.viewfinder"
    private static let resetSymbol = "arrow.counterclockwise"

    private func refineRow(_ tone: DWTone) -> some View {
        actionRow("Refine", Self.refineSymbol, "Still seeing specks? Records the empty room again to remove more of them.", tone) {
            model.recordEmptyRoom()
        }
        .disabled(!isReceiving || model.phoneUpright)
    }

    private func resetRow(_ tone: DWTone) -> some View {
        actionRow("Reset", Self.resetSymbol, "Phone or room moved? Forgets the recording so you can calibrate again.", tone) {
            model.clearEmptyRoom()
        }
    }

    /// One action to a line: its button, and a sentence saying what it does.
    private func actionRow(_ title: String, _ symbol: String, _ sentence: String, _ tone: DWTone,
                           action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Button(action: action) { Label(title, systemImage: symbol).frame(width: 84) }
                .buttonStyle(DWButtonStyle(tone: tone, filled: false))
            Text(sentence).font(.system(size: 12)).foregroundStyle(tone.on.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }

    /// "Once", "2 times": how many recordings make up the calibration.
    private var calibrationCount: String {
        model.calibrations <= 1 ? "Once" : "\(model.calibrations) times"
    }

    /// "Calibrated", or "Refined 2×" once it has been added to.
    private var calibrationWord: String {
        model.calibrations <= 1 ? "Calibrated" : "Refined \(model.calibrations - 1)×"
    }

    @ViewBuilder private func adjustStep(_ tone: DWTone) -> some View {
        stateBlock(tone, symbol: "slider.horizontal.3", word: "Adjust", note: nil)
        ScrollView {
            foldedRows
        }
        .padding(.top, 14)
        cameraNote(tone).padding(.top, 14)
        Button("Done") {
            setupDone = true
            openRow = nil
        }
        .buttonStyle(DWButtonStyle(tone: tone, large: true))
        .padding(.top, 12)
    }

    /// Whether other apps can use the depth yet, and how.
    private func cameraNote(_ tone: DWTone) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: model.cameraReady ? "video.fill" : "video.slash").font(.system(size: 17)).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.cameraReady ? "Virtual camera active" : "Virtual camera not active")
                    .font(.system(size: 16, weight: .semibold))
                Text(model.cameraReady
                     ? "Open the depth in another app: pick “\(CameraConstants.deviceName)” as the camera in TouchDesigner or any app."
                     : cameraWords.note)
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(tone.on)
    }

    // MARK: live

    @ViewBuilder private var liveRail: some View {
        let tone = Self.rail
        head(tone) { DWLockup() } trailing: {
            Button { showSettings = true } label: { Label("Settings", systemImage: "slider.horizontal.3") }
                .buttonStyle(DWButtonStyle(tone: tone))
        }
        TimelineView(.periodic(from: .now, by: 1)) { clock in statusCard(now: clock.date) }
            .padding(.top, 14)
        ScrollView {
            foldedRows
        }
        .padding(.top, 18)
        .disabled(locked)
        .opacity(locked ? 0.5 : 1)
        HStack {
            if locked { DWLabel("Controls are locked") }
            Spacer()
            Button(locked ? "Unlock controls" : "Lock controls") {
                locked.toggle()
                if locked { openRow = nil }
            }
            .buttonStyle(DWButtonStyle(tone: tone, filled: false))
        }
        .padding(.top, 12)
    }

    private func statusCard(now: Date) -> some View {
        let tone: DWTone, symbol: String?, word: String, note: String?
        switch model.link {
        case .receiving where model.phoneUpright:
            (tone, symbol, word, note) = (.problem, "rectangle.portrait.rotate", "Turn the phone sideways",
                                          "The phone is upright. DepthWire works in landscape.")
        case .receiving:
            (tone, symbol, word, note) = (.active, nil, "Receiving depth", nil)
        case .connecting(let name):
            (tone, symbol, word, note) = (.plain, "antenna.radiowaves.left.and.right", "Waiting for depth",
                                          "Found \(name). Keep DepthWire open and in front on the phone.")
        case .searching:
            (tone, symbol, word, note) = (.problem, "exclamationmark.triangle", "No depth from phone",
                                          "Still looking. It reconnects by itself when the phone is back. Check the phone is awake and on the network.")
        }
        let since = model.receivingSince ?? model.lostSince
        let time = since.map { "Since " + $0.formatted(date: .omitted, time: .shortened) } ?? ""
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                DWLabel("Status", color: tone.on, opacity: 1)
                Spacer()
                DWLabel(time, color: tone.on, opacity: 1)
            }
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(tone.on)
                } else {
                    DWMark(height: 22, on: tone.on, fill: tone.fill)
                }
                DWStateWord(text: word, size: 24, color: tone.on)
            }
            .padding(.top, 8)
            if let note {
                Text(note).font(.system(size: 12)).foregroundStyle(tone.on)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
            DWHairline(color: tone.on).padding(.vertical, 10)
            HStack(alignment: .top, spacing: 12) {
                if isReceiving {
                    fact("Connection", connectionInUse == .ethernet ? "Ethernet" : "Wi-Fi", tone)
                    fact("In view", !model.hideRoom ? "Whole room" : model.playerCount > 0 ? "Person" : "Nobody", tone)
                    fact("Running", DW.clock(now.timeIntervalSince(model.receivingSince ?? now)), tone)
                } else {
                    fact("Last frame", model.lostSince.map { "\(Int(now.timeIntervalSince($0))) s ago" } ?? "–", tone)
                    fact("Was running", model.lastRun.map(DW.clock) ?? "–", tone)
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .dwCard(tone)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func fact(_ label: String, _ value: String, _ tone: DWTone) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            DWLabel(label, color: tone.on)
            Text(value).font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(tone.on)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summary(_ row: Row) -> String {
        switch row {
        case .calibration:
            return model.roomState != .ready ? "Not calibrated" : "\(calibrationWord) · room \(model.hideRoom ? "hidden" : "shown")"
        case .range:
            if model.autoRange { return "Automatic" }
            return String(format: "%.1f to %.1f m", model.nearMeters, model.farMeters)
        case .sensitivity:
            return String(format: "%.0f cm", model.thresholdCentimeters)
        case .crop:
            let custom = model.sizeIndex == AppModel.customIndex ? "\(model.outputSize.width) × \(model.outputSize.height)" : nil
            if !model.isCropped { return custom ?? "None" }
            if let custom { return custom + " · cropped" }
            let zoom = model.framing == .fit ? "Whole picture" : String(format: "Zoom %.1f×", model.cropZoom)
            return model.edges.isEmpty ? zoom : zoom + " · sides cut"
        case .output:
            return "\(model.palette.rawValue) · \(model.outputSize.width) × \(model.outputSize.height)"
        }
    }

    private var foldedRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Row.allCases, id: \.self) { row in
                if row != .sensitivity || model.hideRoom { foldedRow(row) }
            }
        }
    }

    /// A boxed drop-down: the whole header is the button, with its arrow in a filled square.
    private func foldedRow(_ row: Row) -> some View {
        let open = openRow == row
        return VStack(alignment: .leading, spacing: 0) {
            Button { openRow = open ? nil : row } label: {
                DWHover { over in
                    HStack(spacing: 10) {
                        Image(systemName: row.symbol).font(.system(size: 14, weight: .medium)).frame(width: 20)
                        Text(row.title).font(.system(size: 14, weight: .semibold))
                        Spacer(minLength: 8)
                        Text(summary(row)).font(.system(size: 12).monospacedDigit()).opacity(0.75).lineLimit(1)
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 13, weight: .bold))
                            .foregroundStyle(over ? DW.ink : DW.paper)
                            .frame(width: 38, height: 38)
                            .background(over ? DW.signal : DW.ink)
                    }
                    .foregroundStyle(DW.ink)
                    .padding(.leading, 12)
                    .background(DW.white)
                    .overlay(Rectangle().strokeBorder(DW.ink, lineWidth: over ? 2 : 0))
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Closes" : "Opens")
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    DWHairline()
                    Group {
                        switch row {
                        case .calibration: calibrationControls
                        case .range: rangeControls
                        case .sensitivity: sensitivityControls
                        case .crop: frameControls
                        case .output: outputControls
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
        .overlay(Rectangle().strokeBorder(DW.ink, lineWidth: 1).allowsHitTesting(false))
    }

    // MARK: controls

    @ViewBuilder private var calibrationControls: some View {
        if model.roomState == .ready {
            controlRow("Calibration", readOnly: true) {
                Text(calibrationWord).font(.system(size: 13, weight: .semibold)).foregroundStyle(DW.ink)
            }
            refineRow(Self.rail)
            DWHairline(opacity: 0.25)
            resetRow(Self.rail)
            DWHairline(opacity: 0.25)
        } else {
            actionRow("Calibrate", Self.calibrateSymbol, "Step out of view. Records the empty room, then shows only people.", Self.rail) {
                model.recordEmptyRoom()
            }
            .disabled(!isReceiving || model.phoneUpright)
            DWHairline(opacity: 0.25)
        }
        if model.roomState == .ready || model.peopleFromCamera {
            controlRow("Hide the empty room") { DWSegment(isOn: $model.hideRoom, tone: Self.rail) }
        }
    }

    @ViewBuilder private var rangeControls: some View {
        sliderRow("Nearest", String(format: "%.1f m", model.nearMeters), $model.nearMeters, 0...3)
            .disabled(model.autoRange)
        sliderRow("Farthest", String(format: "%.1f m", model.farMeters), $model.farMeters, 0.5...10)
            .disabled(model.autoRange)
        HStack(spacing: 8) {
            Button { model.saveRange() } label: {
                Label(model.rangeIsSaved ? "Near / far saved" : "Save near / far",
                      systemImage: model.rangeIsSaved ? "checkmark" : "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .disabled(model.autoRange || model.rangeIsSaved)
            .help("Keeps these distances for the next time DepthWire opens. Otherwise it opens showing the whole range.")
            Button { model.resetRange() } label: {
                Label("Reset near / far", systemImage: Self.resetSymbol).frame(maxWidth: .infinity)
            }
            .disabled(model.autoRange || (model.rangeIsFull && model.savedRange == nil))
            .help("Back to the whole range, 0 to 10 m, and forgets any saved distances.")
        }
        .buttonStyle(DWButtonStyle(tone: Self.rail, filled: false))
        .padding(.vertical, 8)
        DWHairline(opacity: 0.25)
    }

    @ViewBuilder private var sensitivityControls: some View {
        sliderRow("Sensitivity", String(format: "%.0f cm", model.thresholdCentimeters), $model.thresholdCentimeters, 3...60)
        Text("How far in front of the empty room something has to be to show. Lower catches more, higher ignores more specks.")
            .font(.system(size: 12)).foregroundStyle(DW.ink.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 8)
        DWHairline(opacity: 0.25)
    }

    /// Zoom and move the picture, then cut its sides to black.
    @ViewBuilder private var frameControls: some View {
        // moving the zoom leaves the whole-picture setting, instead of doing nothing
        let zoom = Binding(get: { model.cropZoom }, set: { model.framing = .fill; model.cropZoom = $0 })
        controlRow("Zoom") {
            HStack(spacing: 6) {
                zoomButton("Zoom out", "minus.magnifyingglass") { zoom.wrappedValue = max(0.5, ((model.cropZoom - 0.1) * 10).rounded() / 10) }
                Slider(value: zoom, in: 0.5...3).controlSize(.small).frame(width: 130)
                zoomButton("Zoom in", "plus.magnifyingglass") { zoom.wrappedValue = min(3, ((model.cropZoom + 0.1) * 10).rounded() / 10) }
                Text(model.framing == .fit ? "Whole" : String(format: "%.1f×", model.cropZoom))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(DW.ink)
                    .frame(width: 46, alignment: .trailing)
            }
        }
        controlRow("Whole picture, black bars") {
            DWSegment(isOn: Binding(get: { model.framing == .fit }, set: { model.framing = $0 ? .fit : .fill }), tone: Self.rail)
        }
        Group {
            sliderRow("Move left / right", Self.shiftWord(model.cropShiftX), $model.cropShiftX, -1...1)
            sliderRow("Move up / down", Self.shiftWord(model.cropShiftY), $model.cropShiftY, -1...1)
        }
        .disabled(model.framing != .fill)
        edgeRow("Crop left", $model.edgeLeft)
        edgeRow("Crop right", $model.edgeRight)
        edgeRow("Crop top", $model.edgeTop)
        edgeRow("Crop bottom", $model.edgeBottom)
        actionRow("Reset", Self.resetSymbol, "Fills the frame again and uncrops every side.", Self.rail) { model.resetFrame() }
            .disabled(!model.isCropped)
        DWHairline(opacity: 0.25)
        controlRow("Resolution, now \(model.outputSize.width) × \(model.outputSize.height)") {
            Button { showCustomSize = true } label: { Label("Custom…", systemImage: "aspectratio") }
                .buttonStyle(DWButtonStyle(tone: Self.rail, filled: false))
        }
    }

    private static func shiftWord(_ shift: Double) -> String {
        let percent = Int((shift * 100).rounded())
        return percent == 0 ? "0%" : String(format: "%+d%%", percent)
    }

    private func edgeRow(_ label: String, _ value: Binding<Double>) -> some View {
        sliderRow(label, String(format: "%.0f%%", value.wrappedValue * 100), value, 0...0.45)
    }

    private func zoomButton(_ name: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DWHover { over in
                Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(DW.ink)
                    .frame(width: 28, height: 28).background(over ? DW.signal : .clear).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .help(name).accessibilityLabel(name)
    }

    @ViewBuilder private var outputControls: some View {
        controlRow("Colours") {
            DWSegment(options: DepthRenderer.Palette.allCases.map { ($0, $0.rawValue) }, selection: $model.palette, tone: Self.rail)
        }
        controlRow("Size") {
            Picker("", selection: $model.sizeIndex) {
                ForEach(CameraConstants.sizes.indices, id: \.self) { i in
                    Text(Self.sizeName(CameraConstants.sizes[i])).tag(i)
                }
                if let custom = model.customSize {
                    Text(verbatim: "\(custom.width) × \(custom.height)  (custom)").tag(AppModel.customIndex)
                }
            }
            .labelsHidden().fixedSize()
            .help("The size of the picture other apps get. Pick the same size in the other app; if it asks for a different one, the picture is fitted into that with black bars.")
        }
        controlRow("Flip") {
            HStack(spacing: 6) {
                flipButton("Left / right", $model.flipX)
                flipButton("Up / down", $model.flipY)
            }
        }
    }

    private func flipButton(_ title: String, _ isOn: Binding<Bool>) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            DWHover { over in
                Text(title.uppercased()).font(.system(size: 9.5, weight: .medium, design: .monospaced)).tracking(0.5)
                    .foregroundStyle(isOn.wrappedValue && !over ? DW.paper : DW.ink)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(over ? DW.signal : isOn.wrappedValue ? DW.ink : Color.clear)
                    .overlay(Rectangle().strokeBorder(DW.ink, lineWidth: 1))
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    private static func sizeName(_ size: (width: Int32, height: Int32)) -> String {
        let shape = size.width == size.height ? "square" : size.width * 3 == size.height * 4 ? "4:3, the phone's whole picture" : "16:9"
        return "\(size.width) × \(size.height)  (\(shape))"
    }

    private func controlRow<Control: View>(_ label: String, readOnly: Bool = false,
                                           @ViewBuilder control: () -> Control) -> some View {
        let control = control()
        return DWHover { over in
            VStack(spacing: 0) {
                HStack {
                    DWLabel(label, opacity: over && !readOnly ? 1 : 0.7)
                    Spacer(minLength: 8)
                    control
                }
                .frame(minHeight: 38)
                DWHairline(opacity: 0.25)
            }
            .background(rowLight(over && !readOnly))
        }
    }

    /// The light behind a row while it's pointed at, a little wider than the row itself.
    private func rowLight(_ on: Bool) -> some View {
        Rectangle().fill(on ? DW.white : .clear).padding(.horizontal, -11)
    }

    private func sliderRow(_ label: String, _ value: String, _ binding: Binding<Double>, _ range: ClosedRange<Double>,
                           step: Double? = nil) -> some View {
        DWHover { over in
            VStack(spacing: 0) {
                HStack {
                    DWLabel(label, opacity: over ? 1 : 0.7)
                    Spacer(minLength: 8)
                    Text(value).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(DW.ink)
                }
                .padding(.top, 9)
                Group {
                    if let step { Slider(value: binding, in: range, step: step) } else { Slider(value: binding, in: range) }
                }
                .controlSize(.small)
                .tint(over ? DW.signal : DW.ink)
                .padding(.bottom, 5)
                DWHairline(opacity: 0.25)
            }
            .background(rowLight(over))
        }
    }

    // MARK: settings

    @ViewBuilder private var settingsRail: some View {
        let tone = Self.rail
        head(tone) {
            Button { showSettings = false } label: { Label("Back", systemImage: "chevron.left") }
                .buttonStyle(DWButtonStyle(tone: tone))
        } trailing: {
            Button("Reset all") { model.resetToDefaults() }
                .buttonStyle(DWButtonStyle(tone: tone, filled: false))
                .help("Puts every slider and switch back to how DepthWire first opens. Your calibration is kept.")
        }
        HStack(spacing: 10) {
            Image(systemName: "slider.horizontal.3").font(.system(size: 22))
            DWStateWord(text: "Settings", size: 36)
        }
        .foregroundStyle(DW.ink)
        .padding(.top, 12).padding(.bottom, 4)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                group("Connection")
                controlRow("Use", readOnly: true) {
                    Text("Wi-Fi, or Ethernet when plugged in").font(.system(size: 12)).foregroundStyle(DW.ink)
                }

                group("Picture")
                controlRow("Noise filter") {
                    DWSegment(options: DepthPreprocessor.ConfidenceLevel.allCases.map { ($0, $0.label) },
                              selection: $model.minConfidence, tone: tone)
                        .help("Drops readings the LiDAR is unsure about: shiny or dark surfaces, far walls, edges.")
                }
                sliderRow("Steadiness", model.smoothing == 0 ? "Off" : String(format: "%.0f%%", model.smoothing * 100),
                          $model.smoothing, 0...0.9)
                    .help("Averages each point over time to stop flicker. Higher is steadier but a little slower to react.")
                controlRow("Corner view") { DWSegment(isOn: $model.showOverview, tone: tone) }
                    .help("A small view of the phone's whole picture, with what's too near, too far or hidden marked. Other apps never see it.")
                controlRow("Set the distances for me") { DWSegment(isOn: $model.autoRange, tone: tone) }
                    .help("Fits the distances to the people in view, or to the whole scene when nobody is.")

                group("People")
                controlRow("Find people with") {
                    DWSegment(options: [(false, "Room"), (true, "Camera")], selection: $model.peopleFromCamera, tone: tone)
                }
                if model.peopleFromCamera {
                    Text(model.hasPersonMask ? "Uses the phone's colour camera to find people. Needs decent light."
                                             : "The phone isn't sending a person mask yet.")
                        .font(.system(size: 11)).foregroundStyle(DW.mute).padding(.vertical, 6)
                }
                controlRow("Room adapts to slow changes") { DWSegment(isOn: $model.adaptBackground, tone: tone) }
                    .help("Moved furniture slowly blends into the recorded room instead of showing up as a person.")
                controlRow("A colour per person") { DWSegment(isOn: $model.playerColors, tone: tone) }
                    .disabled(!model.hideRoom)
                controlRow("Room box, keep one part") { DWSegment(isOn: $model.crop.enabled, tone: tone) }
                if model.crop.enabled { cropControls }

                group("Virtual camera")
                HStack(spacing: -1) {
                    Button("Reinstall") { model.reinstallExtension() }
                        .buttonStyle(DWButtonStyle(tone: tone, filled: false, large: true))
                    Button("Remove") { model.removeExtension() }
                        .buttonStyle(DWButtonStyle(tone: tone, filled: false, large: true))
                }
                .padding(.top, 8)
                .help("Installs or removes the “\(CameraConstants.deviceName)” virtual camera.")
                if !model.cameraReady {
                    Text(cameraWords.note).font(.system(size: 11)).foregroundStyle(DW.mute).padding(.top, 6)
                }

                group("Setup")
                Button("Run setup again") {
                    setupDone = false
                    step = .connect
                    showSettings = false
                }
                .buttonStyle(DWButtonStyle(tone: tone, filled: false, large: true))
                .padding(.top, 8)
            }
        }
        .scrollIndicators(.hidden)
    }

    private func group(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DWLabel(title, opacity: 1)
            DWHairline()
        }
        .padding(.top, 16)
    }

    @ViewBuilder private var cropControls: some View {
        sliderRow("Phone height", String(format: "%.1f ft", model.crop.phoneHeightFeet), $model.crop.phoneHeightFeet, 0...10, step: 0.1)
        if let tilt = model.phoneTilt {
            controlRow("Phone tilt", readOnly: true) {
                Text(String(format: "%.0f°, measured by the phone", tilt)).font(.system(size: 12)).foregroundStyle(DW.ink)
            }
        } else {
            sliderRow("Phone tilt", String(format: "%.1f°", model.crop.phoneTiltDegrees), $model.crop.phoneTiltDegrees, -45...45, step: 0.5)
        }
        sliderRow("Near", String(format: "%.1f ft", model.crop.nearFeet), $model.crop.nearFeet, 0...20, step: 0.1)
        sliderRow("Far", String(format: "%.1f ft", model.crop.farFeet), $model.crop.farFeet, 1...20, step: 0.1)
        sliderRow("Left", String(format: "%.1f ft", model.crop.leftFeet), $model.crop.leftFeet, 0...15, step: 0.1)
        sliderRow("Right", String(format: "%.1f ft", model.crop.rightFeet), $model.crop.rightFeet, 0...15, step: 0.1)
        sliderRow("Floor", String(format: "%.1f ft", model.crop.floorFeet), $model.crop.floorFeet, 0...6, step: 0.1)
        sliderRow("Top", String(format: "%.1f ft", model.crop.topFeet), $model.crop.topFeet, 1...12, step: 0.1)
        CropPlot(title: "From the side: floor at the bottom, phone at the left", points: model.cropPoints, crop: model.crop, side: true)
            .padding(.top, 8)
        CropPlot(title: "From above: phone at the left", points: model.cropPoints, crop: model.crop, side: false)
            .padding(.top, 6)
    }
}

/// Asks for a resolution. Setting it restarts the virtual camera, so nothing happens until then.
struct CustomSizeSheet: View {
    let current: (width: Int, height: Int)
    let apply: (Int, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var width: String
    @State private var height: String
    @FocusState private var focus: Side?
    private enum Side { case width, height }

    init(current: (width: Int, height: Int), apply: @escaping (Int, Int) -> Void) {
        self.current = current; self.apply = apply
        _width = State(initialValue: String(current.width)); _height = State(initialValue: String(current.height))
    }

    private var size: (width: Int, height: Int)? {
        guard let w = Int(width), let h = Int(height), CameraConstants.allowsCustom(width: w, height: h) else { return nil }
        return (w, h)
    }
    private var isSame: Bool { size.map { $0 == current } ?? false }
    private var problem: String? {
        guard let w = Int(width), let h = Int(height) else { return "Type a number in both." }
        let sides = CameraConstants.customSides
        if !sides.contains(w) || !sides.contains(h) { return String(format: "Each side can be %d to %d.", sides.lowerBound, sides.upperBound) }
        if w % 2 != 0 || h % 2 != 0 { return "Both have to be even numbers." }
        if w * h > CameraConstants.customPixels { return "That's more than 4K. Make one side smaller." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "aspectratio").font(.system(size: 20))
                DWStateWord(text: "Custom resolution", size: 28)
            }
            HStack(alignment: .bottom, spacing: 12) {
                field("Width (X)", $width, .width)
                Text("×").font(.system(size: 18)).padding(.bottom, 10)
                field("Height (Y)", $height, .height)
            }
            .padding(.top, 18)
            Text(problem ?? "The picture is scaled to fill this size. What doesn't fit is cut off.")
                .font(.system(size: 12, weight: problem == nil ? .regular : .semibold))
                .padding(.top, 10)
            Text("This restarts the virtual camera. If another app's picture stops, pick “\(CameraConstants.deviceName)” there again.")
                .font(.system(size: 12)).foregroundStyle(DW.ink.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            HStack(spacing: 8) {
                Button("Cancel") { dismiss() }
                    .buttonStyle(DWButtonStyle(filled: false))
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Change and restart camera") {
                    if let size { apply(size.width, size.height) }
                    dismiss()
                }
                .buttonStyle(DWButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(size == nil || isSame)
            }
            .padding(.top, 22)
        }
        .foregroundStyle(DW.ink)
        .padding(24)
        .frame(width: 420)
        .background(DW.paper)
        .environment(\.colorScheme, .light)
        .onAppear { focus = .width }
    }

    private func field(_ label: String, _ text: Binding<String>, _ side: Side) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DWLabel(label)
            HStack(spacing: 4) {
                TextField("", text: Binding(get: { text.wrappedValue }, set: { text.wrappedValue = String($0.filter(\.isNumber).prefix(4)) }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .focused($focus, equals: side)
                    .accessibilityLabel(label)
                Text("px").font(.system(size: 12)).opacity(0.6)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(DW.white)
            .overlay(Rectangle().strokeBorder(focus == side ? DW.signal : DW.ink, lineWidth: focus == side ? 2 : 1))
        }
    }
}

/// What the phone sees from the side or from above, with the crop box drawn on it. Green
/// dots are kept, gray dots are cropped. Tilt is right when the floor lies flat here.
struct CropPlot: View {
    let title: String
    let points: [SIMD3<Float>]
    let crop: CropSettings
    let side: Bool

    private let spanFeet: Float = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Canvas { context, size in
                let scale = min(size.width / CGFloat(spanFeet), size.height / (side ? 11 : 24))
                func spot(_ forward: Float, _ cross: Float) -> CGPoint {
                    let y = side ? size.height - CGFloat(cross) * scale : size.height / 2 - CGFloat(cross) * scale
                    return CGPoint(x: CGFloat(forward) * scale, y: y)
                }
                for point in points {
                    let cross = side ? point.y : point.x
                    let inside = point.z >= Float(crop.nearFeet) && point.z <= Float(crop.farFeet)
                        && point.x >= -Float(crop.leftFeet) && point.x <= Float(crop.rightFeet)
                        && point.y >= Float(crop.floorFeet) && point.y <= Float(crop.topFeet)
                    let at = spot(point.z, cross)
                    context.fill(Path(CGRect(x: at.x, y: at.y, width: 1.5, height: 1.5)),
                                 with: .color(inside ? .green : .gray.opacity(0.5)))
                }
                let lower = side ? Float(crop.floorFeet) : -Float(crop.leftFeet)
                let upper = side ? Float(crop.topFeet) : Float(crop.rightFeet)
                let a = spot(Float(crop.nearFeet), lower), b = spot(Float(crop.farFeet), upper)
                let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                context.stroke(Path(box), with: .color(.yellow), lineWidth: 1)
            }
            .frame(height: 110)
            .background(Color.black.opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
}
