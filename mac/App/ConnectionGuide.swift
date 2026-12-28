import CoreWLAN
import SwiftUI

/// What this Mac is connected to, looked up every couple of seconds, so the first page can tick
/// off what's already done.
final class MacNetwork: ObservableObject {
    @Published private(set) var onWifi = false
    @Published private(set) var hasCable = false
    private var timer: Timer?

    init() {
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.update() }
    }
    deinit { timer?.invalidate() }

    private func update() {
        let wifi = CWWiFiClient.shared().interfaceNames() ?? []
        let ports = Self.connectedPorts()
        let nowWifi = ports.contains { wifi.contains($0) }
        let nowCable = ports.contains { !wifi.contains($0) }
        if onWifi != nowWifi { onWifi = nowWifi }
        if hasCable != nowCable { hasCable = nowCable }
    }

    /// The "en" ports with an IPv4 address. They only have one while they're connected, also on a
    /// cable straight to the phone, where there is no internet.
    private static func connectedPorts() -> Set<String> {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found = Set<String>()
        var item = list
        while let entry = item?.pointee {
            item = entry.ifa_next
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en"), entry.ifa_addr?.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_RUNNING) != 0 else { continue }
            found.insert(name)
        }
        return found
    }
}

/// Wi-Fi and Ethernet to choose between, a small moving picture of how the phone reaches the Mac
/// that way, and what to do next. The one carrying depth is orange.
struct ConnectionGuide: View {
    enum Kind { case wifi, ethernet }
    enum Phase { case looking, found, receiving }

    /// How the depth is arriving, while it is.
    var inUse: Kind?
    var phase: Phase
    var phone: String
    /// The port on the phone that depth is coming from, for anyone setting up a firewall or network.
    var port: UInt16?
    var onWifi: Bool
    var hasCable: Bool
    /// The one clicked on, to read how it's set up.
    @State private var picked: Kind?

    private var shown: Kind { picked ?? inUse ?? (!onWifi && hasCable ? .ethernet : .wifi) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: -1) {
                tile(.wifi, "wifi", "Wi-Fi", inUse == .wifi ? "In use" : onWifi ? "Connected" : "Not connected")
                tile(.ethernet, "cable.connector", "Ethernet", inUse == .ethernet ? "In use" : hasCable ? "Plugged in" : "Not plugged in")
            }
            VStack(alignment: .leading, spacing: 12) {
                ConnectionPicture(kind: shown, flowing: inUse == shown)
                DWHairline(opacity: 0.25)
                words
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DW.white)
            .overlay(Rectangle().strokeBorder(DW.ink, lineWidth: 1))
            .offset(y: -1)
        }
        .onChange(of: inUse) { _, _ in picked = nil }
    }

    private func tile(_ kind: Kind, _ symbol: String, _ name: String, _ detail: String) -> some View {
        let active = inUse == kind, open = shown == kind
        return Button { picked = kind } label: {
            DWHover { over in
                let front = open && !active ? DW.paper : DW.ink
                HStack(spacing: 9) {
                    Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.system(size: 14, weight: .semibold))
                        Text(detail).font(.system(size: 11)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(front)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(active ? DW.signal : open ? DW.ink : over ? DW.white : Color.clear)
                .overlay(Rectangle().strokeBorder(DW.ink, lineWidth: over && !open ? 2 : 1))
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(open ? .isSelected : [])
    }

    @ViewBuilder private var words: some View {
        if inUse == shown {
            VStack(alignment: .leading, spacing: 4) {
                Text("Receiving depth over \(shown == .wifi ? "Wi-Fi" : "Ethernet")").font(.system(size: 14, weight: .semibold))
                Text(shown == .wifi ? "From \(phone). Keep it on the same Wi-Fi as this Mac."
                                    : "From \(phone). Keep the cable plugged in at both ends.")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                if let port {
                    // verbatim: a port is not a quantity, so no thousands separator
                    Text(verbatim: "iPhone port: TCP \(port)").font(.system(size: 12).monospacedDigit())
                        .textSelection(.enabled)
                }
            }
            .foregroundStyle(DW.ink)
        } else {
            let reached = phase == .found && inUse == nil
            VStack(alignment: .leading, spacing: 7) {
                Text(inUse != nil ? "To switch to \(shown == .wifi ? "Wi-Fi" : "Ethernet")"
                     : reached ? "Found \(phone), waiting for depth" : "To get depth over \(shown == .wifi ? "Wi-Fi" : "Ethernet")")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(DW.ink)
                switch shown {
                case .wifi:
                    stepLine(1, onWifi ? "This Mac is on Wi-Fi." : "Connect this Mac to Wi-Fi.", done: onWifi)
                    stepLine(2, "Put the iPhone on the same Wi-Fi as this Mac.", done: reached && onWifi)
                    stepLine(3, inUse == .ethernet ? "Unplug the cable. Depth moves to Wi-Fi by itself."
                                                   : "Open DepthWire on the iPhone and keep it on screen.")
                case .ethernet:
                    stepLine(1, hasCable ? "A cable is plugged into this Mac."
                                         : "Plug the cable into this Mac. No Ethernet port? Use an adapter.", done: hasCable)
                    stepLine(2, "Plug an Ethernet adapter into the iPhone, and the other end of the cable into it.")
                    stepLine(3, inUse == .wifi ? "Depth moves to the cable by itself."
                                               : "Open DepthWire on the iPhone and keep it on screen.")
                }
            }
        }
    }

    private func stepLine(_ number: Int, _ text: String, done: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if done { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                else { Text("\(number)").font(.system(size: 11, weight: .semibold, design: .monospaced)) }
            }
            .frame(width: 14)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(DW.ink.opacity(done ? 0.55 : 1))
    }
}

/// The phone on the left, the Mac on the right and what's between them. Orange squares run all the
/// way across while depth arrives; grey ones give out halfway while it doesn't.
private struct ConnectionPicture: View {
    var kind: ConnectionGuide.Kind
    var flowing: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private var stops: [(symbol: String, name: String)] {
        kind == .wifi
            ? [("iphone.landscape", "iPhone"), ("wifi", "Same Wi-Fi"), ("laptopcomputer", "This Mac")]
            : [("iphone.landscape", "iPhone"), ("cable.connector", "Adapter"), ("cable.connector", "Adapter"), ("laptopcomputer", "This Mac")]
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { clock in
            let time = still ? 0 : clock.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                let inset: CGFloat = 32, line: CGFloat = 18, half: CGFloat = 20
                let xs = stops.indices.map { inset + (geo.size.width - inset * 2) * CGFloat($0) / CGFloat(stops.count - 1) }
                Canvas { context, _ in
                    for (a, b) in zip(xs, xs.dropFirst()) {
                        var path = Path()
                        path.move(to: CGPoint(x: a + half, y: line)); path.addLine(to: CGPoint(x: b - half, y: line))
                        // a cable is a solid line, Wi-Fi a dotted one
                        context.stroke(path, with: .color(DW.ink.opacity(0.35)),
                                       style: StrokeStyle(lineWidth: 1.5, dash: kind == .wifi ? [2, 4] : []))
                    }
                    let start = xs[0], length = xs[xs.count - 1] - start
                    // waiting: they set off from the phone and give out before the Mac
                    let reach = flowing ? 1 : 0.62, count = flowing ? 9 : 5
                    for i in 0..<count {
                        let part = (time / (flowing ? 2.4 : 2.8) + Double(i) / Double(count)).truncatingRemainder(dividingBy: 1)
                        let along = part * reach
                        let x = start + length * CGFloat(along)
                        guard !xs.contains(where: { abs($0 - x) < half }) else { continue }   // passes behind the icons
                        let strength = flowing ? 1 : 1 - part
                        context.fill(Path(CGRect(x: x - 3, y: line - 3, width: 6, height: 6)),
                                     with: .color((flowing ? DW.signal : DW.mute).opacity(strength)))
                    }
                }
                ForEach(stops.indices, id: \.self) { i in
                    VStack(spacing: 5) {
                        Image(systemName: stops[i].symbol).font(.system(size: 19, weight: .medium)).frame(height: 26)
                            // the Mac waits, faded, until depth gets there
                            .opacity(!flowing && i == stops.count - 1 ? 0.4 : 1)
                        Text(stops[i].name).font(.system(size: 10.5)).fixedSize()
                    }
                    .foregroundStyle(DW.ink)
                    .position(x: xs[i], y: 28)
                }
            }
        }
        .frame(height: 50)
        .accessibilityHidden(true)
    }
}
