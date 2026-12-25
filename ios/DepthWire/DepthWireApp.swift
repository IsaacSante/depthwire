import SwiftUI

@main
struct DepthWireApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

/// One screen: the depth picture, and a card saying whether it's reaching the Mac.
/// Everything else lives behind Settings, so the phone can be mounted and left alone.
struct ContentView: View {
    @StateObject private var controller = StreamController()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("dimScreen") private var dimScreen = true
    @State private var showSettings = false
    /// When depth started reaching a Mac, for the running time.
    @State private var sendingSince: Date?
    @State private var lastTouch = Date()
    /// Since when the phone has been held sideways without iOS turning anything.
    @State private var stuckSince: Date?

    private var isSending: Bool { if case .sending = link { return true }; return false }

    #if DEBUG
    /// `-demo sending` (or `looking`, `nonetwork`, `rotationlock`) shows that state in the simulator, which has no LiDAR.
    private static let demo = UserDefaults.standard.string(forKey: "demo")
    #else
    private static let demo: String? = nil
    #endif
    private var link: StreamController.Link {
        switch Self.demo {
        case "sending": return .sending(count: 1, via: "Wi-Fi")
        case "looking", "nonetwork", "rotationlock": return .waiting
        default: return controller.link
        }
    }
    private var network: String? {
        switch Self.demo {
        case "nonetwork": return nil
        case .some: return "Wi-Fi"
        default: return controller.network
        }
    }
    private var isSupported: Bool { Self.demo != nil || controller.isSupported }

    var body: some View {
        GeometryReader { geo in
            // by the screen's own shape, so it never depends on how iOS classes the device
            let landscape = geo.size.width > geo.size.height
            TimelineView(.periodic(from: .now, by: 1)) { clock in
                let dimmed = dimScreen && isSending && !showSettings && clock.date.timeIntervalSince(lastTouch) > 60
                ZStack {
                    // first, whichever way the phone is held: nothing else matters without LiDAR
                    if !isSupported {
                        needsPro
                    } else if !landscape {
                        // by the clock, not by counting updates: this redraws with every depth frame
                        if let stuckSince, clock.date.timeIntervalSince(stuckSince) > 2.5 { rotationLocked } else { turnThePhone }
                    } else {
                        if showSettings {
                            settings(landscape: landscape)
                        } else {
                            overlay(now: clock.date, landscape: landscape)
                        }
                        if dimmed { dimmedScreen(now: clock.date) }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .statusBarHidden(true)
                .onChange(of: clock.date) { _, _ in
                    let stuck = !landscape && (controller.seemsRotationLocked || Self.demo == "rotationlock")
                    if stuck != (stuckSince != nil) { stuckSince = stuck ? Date() : nil }
                }
            }
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        // any touch wakes a dimmed screen and restarts its minute
        .simultaneousGesture(TapGesture().onEnded { lastTouch = Date() })
        // streams as soon as it opens, and picks up again when it comes back from a lock or the
        // background, so an unattended setup never needs a button press
        .onAppear {
            controller.startSession()
            if isSupported, !controller.isStreaming { controller.setStreaming(true) }
            if isSending { sendingSince = Date() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, isSupported { controller.resume(); lastTouch = Date() }
        }
        .onChange(of: isSending) { _, sending in
            sendingSince = sending ? Date() : nil
            lastTouch = Date()
        }
    }

    // MARK: the picture

    /// The depth picture fills the screen. It is darkened a little at the top and bottom so the
    /// words drawn straight on it stay readable whatever the room looks like.
    private var picture: some View {
        // The whole picture, never cropped and never drawn over: what's on screen is exactly what
        // is sent to the Mac. It is an overlay of a plain colour so it can never set the layout's size.
        Color.black.overlay {
            if let preview = controller.preview ?? Self.demoPicture {
                Image(decorative: preview, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .clipped()
    }

    /// Stands in for depth in the simulator: a 4:3 picture in light and mid greys, like the real one.
    private static let demoPicture: CGImage? = {
        guard demo != nil else { return nil }
        let width = 320, height = 240
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = UInt8(110 + (x * 90 / width + y * 40 / height) % 120) } }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()

    /// DepthWire sends a landscape picture only. Held upright, the screen says so and nothing else.
    private var turnThePhone: some View {
        notice("rectangle.portrait.rotate", "Turn the phone\nsideways",
               "If the screen doesn't turn, switch off rotation lock in Control Center.")
    }

    /// The phone is sideways and the screen didn't follow. Turned to match how it is being held.
    private var rotationLocked: some View {
        GeometryReader { geo in
            notice("lock.rotation", "Rotation is\nlocked",
                   "Open Control Center and switch off rotation lock. DepthWire only works sideways.")
                .frame(width: geo.size.height, height: geo.size.width)
                .rotationEffect(.degrees((controller.sidewaysTilt ?? -1) < 0 ? 90 : -90))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .background(Color.black.ignoresSafeArea())
    }

    private var needsPro: some View {
        notice("exclamationmark.triangle", "This iPhone\nhas no LiDAR",
               "DepthWire needs an iPhone Pro\nor Pro Max, 12 Pro or later.")
    }

    /// A full-screen message, for when there is nothing else to show.
    private func notice(_ symbol: String, _ word: String, _ note: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 44, weight: .regular))
                .foregroundStyle(DW.signal)
            DWStateWord(text: word, size: 34, color: .white, alignment: .center)
            Text(note)
                .font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                .frame(maxWidth: 300)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }

    // MARK: what's drawn on it

    private struct Look {
        var symbol: String?      // nil shows the mark
        var word: String
        var note: String?
        var isProblem = false
    }

    private var look: Look {
        switch link {
        case .sending:
            return Look(symbol: nil, word: "Sending depth\nto Mac", note: controller.thermalNote)
        case .waiting:
            if network == nil {
                return Look(symbol: "exclamationmark.triangle", word: "No network",
                            note: "Join the same Wi-Fi as your Mac, or plug in an Ethernet adapter.", isProblem: true)
            }
            return Look(symbol: "magnifyingglass", word: "Looking\nfor Mac", note: "Open DepthWire on your Mac.")
        case .problem(let text):
            return Look(symbol: "exclamationmark.triangle", word: text, note: controller.status, isProblem: true)
        case .stopped:
            return Look(symbol: "pause", word: "Not sending", note: "Sending is turned off.")
        }
    }

    private var connectionInUse: DWConnection.Use {
        if case .sending(_, let via) = link { return via == "a cable" ? .ethernet : .wifi }
        switch network {
        case "a cable": return .ethernet
        case "Wi-Fi": return .wifi
        default: return .none
        }
    }

    /// The state along the top, the picture in the middle, the readings along the bottom.
    /// Nothing is drawn over the picture.
    private func overlay(now: Date, landscape: Bool) -> some View {
        VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                state
                Spacer(minLength: 8)
                if link == .stopped, isSupported {
                    Button("Start sending") { controller.setStreaming(true) }
                        .buttonStyle(DWButtonStyle(tone: .problem))
                }
                Button { showSettings = true } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(DWButtonStyle(tone: .problem))
            }
            picture
            readings(now: now)
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 2)
    }

    private var state: some View {
        let look = look
        return HStack(alignment: .center, spacing: 10) {
            if let symbol = look.symbol {
                Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                    .foregroundStyle(look.isProblem ? DW.signal : .white)
            } else {
                DWLineD(height: 24, color: DW.signal)
            }
            DWStateWord(text: look.word.replacingOccurrences(of: "\n", with: " "), size: 24, color: .white)
                .layoutPriority(1)
            if let note = look.note {
                Text(note).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                    .lineLimit(2).padding(.leading, 4)
            }
        }
    }

    /// Which connection is in use on the left; who it's going to, how fast and for how long on the right.
    private func readings(now: Date) -> some View {
        let use = connectionInUse
        return HStack(alignment: .bottom, spacing: 24) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 14) {
                    connection("wifi", "Wi-Fi", active: use == .wifi,
                               detail: use == .wifi ? (isSending ? "In use" : "Default") : use == .ethernet ? "Standby" : "Not joined")
                    connection("cable.connector", "Ethernet", active: use == .ethernet,
                               detail: use == .ethernet ? (isSending ? "In use" : "Plugged in")
                                   : network == "a cable" ? "Plugged in" : use == .wifi ? "Plug in a cable" : "Not plugged in")
                }
                Text("Phone and Mac must both use the same one.")
                    .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.6))
            }
            .frame(width: 310)
            Spacer(minLength: 0)
            if case .sending(let count, _) = link {
                HStack(alignment: .top, spacing: 14) {
                    reading("To", count == 1 ? "1 Mac" : "\(count) Mac apps")
                    reading("Rate", String(format: "%.0f fps", controller.fps))
                    reading("Running", DW.clock(now.timeIntervalSince(sendingSince ?? now)))
                }
                .frame(width: 270)
                .padding(.bottom, 4)
            }
        }
    }

    /// One of the two connections: a line above it when it's the one in use, faded when it isn't.
    private func connection(_ symbol: String, _ name: String, active: Bool, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(active ? DW.signal : Color.white.opacity(0.35)).frame(height: active ? 3 : 1)
                .frame(height: 3, alignment: .top)
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    DWLabel(name, color: .white, opacity: 1)
                    Text(detail).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .foregroundStyle(.white)
            .opacity(active ? 1 : 0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reading(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            DWLabel(label, color: .white, opacity: 0.75)
            Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: settings

    /// Settings cover the picture with a dark sheet: a list is unreadable over moving depth.
    private func settings(landscape: Bool) -> some View {
        let tone = DWTone(fill: .clear, on: .white)
        let segment = DWTone(fill: .black, on: .white)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                DWStateWord(text: "Settings", size: 28, color: .white)
                Spacer()
                Button("Done") { showSettings = false }.buttonStyle(DWButtonStyle(tone: .problem))
            }
            DWRule(color: .white).padding(.top, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    row("Connection") {
                        Text("Wi-Fi, or Ethernet when plugged in").font(.system(size: 12)).foregroundStyle(.white)
                    }
                    if controller.isLidarCameraSupported, controller.depthSource == .lidarCamera {
                        row("Fill holes") {
                            DWSegment(isOn: Binding(get: { controller.fillHoles }, set: { controller.setFillHoles($0) }), tone: segment)
                        }
                    }
                    row("Person mask, fast") {
                        DWSegment(isOn: Binding(get: { controller.fastMask }, set: { controller.setFastMask($0) }), tone: segment)
                    }
                    row("Dim screen after 1 min") { DWSegment(isOn: $dimScreen, tone: segment) }
                    DWFact(label: "Depth", value: String(format: "%.0f fps", controller.depthFps), tone: tone)
                    DWFact(label: "Sent", value: controller.isStreaming ? String(format: "%.0f fps", controller.fps) : "–", tone: tone)
                    DWFact(label: "Mask", value: controller.isStreaming
                           ? String(format: "%.0f fps · %.0f ms", controller.maskFps, controller.maskMilliseconds) : "–", tone: tone)
                    DWFact(label: "Held", value: controller.orientationName, tone: tone)
                    if let note = controller.thermalNote {
                        Label(note, systemImage: "thermometer.high").font(.system(size: 12))
                            .foregroundStyle(DW.signal).padding(.top, 10)
                    }
                    Button(controller.isStreaming ? "Stop sending" : "Start sending") {
                        controller.setStreaming(!controller.isStreaming)
                    }
                    .buttonStyle(DWButtonStyle(tone: .problem, filled: !controller.isStreaming, large: true))
                    .disabled(!isSupported)
                    .padding(.top, 16)
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, landscape ? 8 : 20)
        .padding(.vertical, landscape ? 18 : 14)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }

    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(spacing: 0) {
            HStack {
                DWLabel(label, color: .white, opacity: 0.8)
                Spacer(minLength: 8)
                control()
            }
            .padding(.vertical, 8)
            DWHairline(color: .white, opacity: 0.6)
        }
    }

    // MARK: long runs

    /// A black screen for unattended hours: saves the display and keeps the phone cooler.
    /// Depth keeps going; a touch brings the picture back.
    private func dimmedScreen(now: Date) -> some View {
        var facts = [connectionInUse == .ethernet ? "Ethernet" : "Wi-Fi", String(format: "%.0f fps", controller.fps)]
        if let since = sendingSince { facts.append(DW.clock(now.timeIntervalSince(since))) }
        return ZStack(alignment: .bottomLeading) {
            Color.black
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    DWLineD(height: 34, color: DW.signal)
                    DWStateWord(text: "Sending depth", size: 34, color: Color(white: 0.55))
                }
                DWLabel(facts.joined(separator: " · "), color: .white, opacity: 0.55)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 60)
            DWLabel("Tap to wake", color: .white, opacity: 0.3).padding(.horizontal, 60).padding(.bottom, 26)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
    }
}
