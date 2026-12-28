import Foundation
import Network

/// Finds the iPhone over Bonjour (Ethernet, Wi-Fi or peer-to-peer) and reads depth frames.
/// A cable is always preferred: it's tried first, and depth moves to it when one is plugged in later.
final class DepthReceiver {
    let queue = DispatchQueue(label: "depthwire.receiver", qos: .userInteractive)

    /// One received frame; planes are `width * height`, see `DepthWireProtocol`.
    struct Frame {
        var depth: Data          // UInt16 millimeters, 0 = no reading
        var confidence: Data?    // UInt8 0 low, 1 medium, 2 high
        var personMask: Data?    // UInt8, 255 = person
        var camera: DepthWireProtocol.CameraInfo? // the phone's lens and which way is down
        var width: Int
        var height: Int
        /// The phone is being held upright instead of in landscape.
        var isUpright = false
    }

    /// Called on `queue`.
    var onFrame: ((Frame) -> Void)?
    /// Called on `queue`.
    var onStatus: ((String) -> Void)?

    /// Where the link to the phone stands. Called on `queue`.
    enum Link: Equatable {
        case searching                 // no phone found on the network
        case connecting(String)        // found one, no depth yet
        case receiving(String, String) // phone's name, " over Wi-Fi" / " over a cable…"
    }
    var onLink: ((Link) -> Void)?
    /// The port on the phone that depth is coming from. Called on `queue`.
    var onPort: ((UInt16?) -> Void)?

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var watchdog: DispatchSourceTimer?
    private var lastFrame = Date()
    private var link = Link.searching { didSet { if link != oldValue { onLink?(link) } } }
    private var phoneName = "iPhone"
    private var via = ""
    /// Phones that were tried and sent nothing. They wait their turn until every other one
    /// has been tried, so one that never sends (asleep, or an app left open somewhere that
    /// has no depth to give) can't keep the Mac from reaching the one that does.
    private var silent: [NWEndpoint] = []
    private var current: NWEndpoint?
    private var gotFrame = false
    /// Whether `connection` was made over the cable on purpose.
    private var onCable = false
    /// A second connection, over the cable, being opened while depth still arrives over Wi-Fi.
    private var cableTrial: NWConnection?
    /// A cable that didn't work is left alone until then, so Wi-Fi gets its turn.
    private var skipCableUntil = Date.distantPast

    func start() {
        queue.async { [self] in
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type: DepthWireProtocol.serviceType, domain: nil), using: params)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                self?.connectIfNeeded(results)
                self?.moveToCableIfPossible(results)
            }
            browser.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed(let error):
                    self?.onStatus?("Bonjour failed: \(error)")
                case .waiting(let error):
                    // Typically "PolicyDenied" when Local Network access is off for this app.
                    self?.onStatus?("Bonjour blocked: \(error) — allow DepthWire under Privacy & Security → Local Network")
                default:
                    break
                }
            }
            browser.start(queue: queue)
            self.browser = browser
            // A connection that hangs or goes quiet is dropped after 3 s and tried again, and a phone
            // that shows up while nothing is connected is picked up without waiting for a change.
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                if let connection = self.connection {
                    if Date().timeIntervalSince(self.lastFrame) > 3 {
                        self.onStatus?("No depth from \(self.phoneName) for 3 seconds, reconnecting…")
                        connection.cancel()
                    } else if let results = self.browser?.browseResults {
                        self.moveToCableIfPossible(results)
                    }
                } else if let results = self.browser?.browseResults, !results.isEmpty {
                    self.connectIfNeeded(results)
                }
            }
            timer.resume()
            watchdog = timer
            onStatus?("Looking for your iPhone… open DepthWire on it")
        }
    }

    private func connectIfNeeded(_ results: Set<NWBrowser.Result>) {
        guard connection == nil, !results.isEmpty else { return }
        // In a steady order, the first one that hasn't just been tried and found silent.
        let found = results.map(\.endpoint).sorted { $0.debugDescription < $1.debugDescription }
        silent.removeAll { !found.contains($0) }
        if found.allSatisfy({ silent.contains($0) }) { silent = [] }
        guard let endpoint = found.first(where: { !silent.contains($0) }) else { return }

        let connection: NWConnection
        if let cable = results.first(where: { $0.endpoint == endpoint }).flatMap(cable(to:)) {
            connection = Self.connection(to: endpoint, over: cable)
            onCable = true
        } else {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            connection = NWConnection(to: endpoint, using: params)
            onCable = false
        }
        phoneName = Self.name(of: endpoint)
        link = .connecting(phoneName)
        onStatus?("Found \(phoneName), connecting…")
        use(connection, to: endpoint)
        connection.start(queue: queue)
    }

    /// The wired link a phone can be reached over, unless it was just tried and didn't work.
    private func cable(to result: NWBrowser.Result) -> NWInterface? {
        guard Date() >= skipCableUntil else { return nil }
        return result.interfaces.first { $0.type == .wiredEthernet }
    }

    private static func connection(to endpoint: NWEndpoint, over cable: NWInterface) -> NWConnection {
        let params = NWParameters.tcp
        params.requiredInterface = cable   // left to itself the system may pick Wi-Fi
        guard case .service(let name, let type, let domain, _) = endpoint else {
            return NWConnection(to: endpoint, using: params)
        }
        return NWConnection(to: .service(name: name, type: type, domain: domain, interface: cable), using: params)
    }

    private static func name(of endpoint: NWEndpoint) -> String {
        if case .service(let name, _, _, _) = endpoint { return name }
        return "iPhone"
    }

    /// Depth is arriving over Wi-Fi and the same phone is now on a cable too: open a connection
    /// over the cable, and let go of Wi-Fi only once depth arrives on it, so a bad cable never
    /// interrupts anything.
    private func moveToCableIfPossible(_ results: Set<NWBrowser.Result>) {
        guard let connection, gotFrame, !onCable, cableTrial == nil,
              connection.currentPath?.usesInterfaceType(.wiredEthernet) != true,
              let result = results.first(where: { Self.name(of: $0.endpoint) == phoneName }),
              let cable = cable(to: result) else { return }
        let endpoint = result.endpoint
        let trial = Self.connection(to: endpoint, over: cable)
        cableTrial = trial
        trial.stateUpdateHandler = { [weak self, weak trial] state in
            guard let self, let trial, self.cableTrial === trial else { return }
            switch state {
            case .ready:
                self.readHeader(on: trial) { [weak self] header in
                    guard let self, self.cableTrial === trial else { return }
                    self.cableTrial = nil
                    let old = self.connection
                    self.onCable = true
                    self.use(trial, to: endpoint)
                    old?.cancel()
                    self.noteConnected(trial)
                    self.receivePayload(header, on: trial)
                }
            case .waiting, .failed, .cancelled:
                self.cableTrial = nil
                self.skipCableUntil = Date() + 15
                trial.cancel()
            default:
                break
            }
        }
        trial.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 3) { [weak self, weak trial] in
            guard let self, let trial, self.cableTrial === trial else { return }
            trial.cancel()
        }
    }

    private func noteConnected(_ connection: NWConnection) {
        via = Self.describe(connection.currentPath)
        // usually `DepthWireProtocol.usbPort`, but the phone takes any free one when that is in use
        if case .hostPort(_, let port) = connection.currentPath?.remoteEndpoint { onPort?(port.rawValue) } else { onPort?(nil) }
        onStatus?("Connected to \(phoneName)\(via)")
    }

    /// Makes `connection` the one depth is read from.
    private func use(_ connection: NWConnection, to endpoint: NWEndpoint) {
        self.connection = connection
        current = endpoint
        gotFrame = false
        lastFrame = Date()   // a new connection gets 3 s to start sending

        if onCable {
            // unplugged: go back to Wi-Fi right away instead of waiting for the watchdog
            connection.viabilityUpdateHandler = { [weak connection] viable in
                if !viable { connection?.cancel() }
            }
        }
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                self.noteConnected(connection)
                self.receiveHeader(on: connection)
            case .waiting:
                connection.cancel()
            case .failed, .cancelled:
                guard self.connection === connection else { return }
                self.connection = nil
                if self.onCable, !self.gotFrame {
                    // nothing came over the cable: the same phone may still answer over Wi-Fi
                    self.skipCableUntil = Date() + 15
                } else if !self.gotFrame, let current = self.current, !self.silent.contains(current) {
                    // it sent nothing: try any other phone before this one again
                    self.silent.append(current)
                }
                self.link = .searching
                self.onStatus?("Looking for your iPhone… open DepthWire on it")
                self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self, let results = self.browser?.browseResults else { return }
                    self.connectIfNeeded(results)
                }
            default:
                break
            }
        }
    }

    /// " over Wi-Fi", " over an Ethernet cable"…: which link the depth is arriving on.
    private static func describe(_ path: NWPath?) -> String {
        guard let path else { return "" }
        if path.usesInterfaceType(.wiredEthernet) {
            // a phone on a USB cable shows up as a wired link too
            return " over a cable (Ethernet or USB)"
        }
        if path.usesInterfaceType(.wifi) { return " over Wi-Fi" }
        if path.usesInterfaceType(.other) { return " over a direct link" }
        return ""
    }

    private func receiveHeader(on connection: NWConnection) {
        readHeader(on: connection) { [weak self] header in self?.receivePayload(header, on: connection) }
    }

    private func readHeader(on connection: NWConnection, then: @escaping (DepthWireProtocol.Header) -> Void) {
        let size = DepthWireProtocol.headerSize
        connection.receive(minimumIncompleteLength: size, maximumLength: size) { data, _, _, error in
            guard error == nil, let data, let header = DepthWireProtocol.Header(data),
                  header.compressedLength > 0 else {
                connection.cancel()
                return
            }
            then(header)
        }
    }

    private func receivePayload(_ header: DepthWireProtocol.Header, on connection: NWConnection) {
        let length = Int(header.compressedLength)
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, data.count == length else {
                connection.cancel()
                return
            }
            // the last of the old link, after depth moved to the cable
            guard self.connection === connection else { return }
            let width = Int(header.width)
            let height = Int(header.height)
            let pixels = width * height
            if Int(header.rawLength) == header.expectedRawLength,
               let raw = DepthWireProtocol.decompress(data, rawLength: Int(header.rawLength)) {
                var offset = raw.startIndex
                func plane(_ bytes: Int) -> Data {
                    defer { offset += bytes }
                    return Data(raw[offset..<(offset + bytes)])
                }
                let depth = plane(pixels * 2)
                let confidence = header.flags.contains(.confidence) ? plane(pixels) : nil
                let mask = header.flags.contains(.personMask) ? plane(pixels) : nil
                let camera = header.flags.contains(.camera)
                    ? DepthWireProtocol.CameraInfo(plane(DepthWireProtocol.CameraInfo.byteCount)) : nil
                self.lastFrame = Date()
                self.gotFrame = true
                self.silent = []
                self.link = .receiving(self.phoneName, self.via)
                self.onFrame?(Frame(depth: depth, confidence: confidence, personMask: mask, camera: camera,
                                    width: width, height: height,
                                    // an older phone app sends a tall picture instead of the flag
                                    isUpright: header.flags.contains(.upright) || height > width))
            }
            self.receiveHeader(on: connection)
        }
    }
}
