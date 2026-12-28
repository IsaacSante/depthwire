import SwiftUI

/// The look both apps share: four colours, heavy state words, small mono labels,
/// square buttons and the three-line detail taken from the logo.
enum DW {
    static let ink = Color(red: 11 / 255, green: 11 / 255, blue: 11 / 255)
    static let paper = Color(red: 230 / 255, green: 229 / 255, blue: 225 / 255)
    static let white = Color(red: 246 / 255, green: 245 / 255, blue: 241 / 255)
    static let signal = Color(red: 255 / 255, green: 74 / 255, blue: 28 / 255)
    static let mute = Color(red: 107 / 255, green: 106 / 255, blue: 102 / 255)

    /// "02:14:07"
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}

/// A card's colours: what it's filled with and what's drawn on it.
struct DWTone: Equatable {
    var fill: Color
    var on: Color
    /// Waiting or idle.
    static let plain = DWTone(fill: DW.white, on: DW.ink)
    /// Depth is moving.
    static let active = DWTone(fill: DW.signal, on: DW.ink)
    /// Something is wrong.
    static let problem = DWTone(fill: DW.ink, on: DW.white)
}

/// Small capital label in the mono face.
struct DWLabel: View {
    let text: String
    var color = DW.ink
    var opacity = 0.7
    init(_ text: String, color: Color = DW.ink, opacity: Double = 0.7) {
        self.text = text; self.color = color; self.opacity = opacity
    }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .tracking(0.6)
            .foregroundStyle(color.opacity(opacity))
            .lineLimit(1)
    }
}

/// The big word that says what is happening.
struct DWStateWord: View {
    let text: String
    var size: CGFloat
    var color = DW.ink
    var alignment = HorizontalAlignment.leading
    var body: some View {
        // one Text a line, so the lines can sit closer than the system's own line spacing
        VStack(alignment: alignment, spacing: -size * 0.14) {
            ForEach(Array(text.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                Text(String(line))
                    .font(.system(size: size, weight: .bold))
                    .tracking(-size * 0.04)
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
    }
}

/// Three thin lines, used under headers.
struct DWRule: View {
    var color = DW.ink
    var body: some View {
        VStack(spacing: 2) {
            ForEach(0..<3, id: \.self) { _ in Rectangle().fill(color).frame(height: 1) }
        }
    }
}

struct DWHairline: View {
    var color = DW.ink
    var opacity = 1.0
    var body: some View { Rectangle().fill(color.opacity(opacity)).frame(height: 1) }
}

extension View {
    /// Fills a card and draws three nested outlines just inside its edge.
    func dwCard(_ tone: DWTone) -> some View {
        background(tone.fill)
            .overlay {
                ZStack {
                    Rectangle().strokeBorder(tone.on, lineWidth: 1)
                    Rectangle().strokeBorder(tone.on, lineWidth: 1).padding(3)
                    Rectangle().strokeBorder(tone.on, lineWidth: 1).padding(6)
                }
                .allowsHitTesting(false)
            }
    }
}

/// The letter D as a single line, the skeleton the mark is drawn from.
struct DWLetterD: Shape {
    func path(in rect: CGRect) -> Path {
        let h = rect.height, x = rect.minX, y = rect.minY
        var path = Path()
        path.move(to: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: x + h * 0.25, y: y))
        path.addArc(center: CGPoint(x: x + h * 0.25, y: y + h / 2), radius: h / 2,
                    startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: x, y: y + h))
        path.closeSubpath()
        return path
    }
}

/// The mark: a D drawn as three parallel lines. `on` is the line colour, `fill` what's behind it.
struct DWMark: View {
    var height: CGFloat
    var on = DW.ink
    var fill = DW.white
    var body: some View {
        let unit = height / 28.8          // five units of line and gap around a 100-unit letter
        let cap = height - unit * 5
        ZStack {
            ForEach(0..<3, id: \.self) { layer in
                DWLetterD()
                    .stroke(layer == 1 ? fill : on,
                            style: StrokeStyle(lineWidth: unit * CGFloat(5 - layer * 2), lineCap: .square, lineJoin: .round))
            }
        }
        .frame(width: cap * 0.75, height: cap)
        .frame(width: cap * 0.75 + unit * 5, height: height)
    }
}

/// The same mark for use over a picture, where there is no flat colour to draw the gaps with.
struct DWLineD: View {
    var height: CGFloat
    var color = DW.ink
    var body: some View {
        // the ordinary mark in white on black, turned into a stencil: only its lines are kept
        color.mask { DWMark(height: height, on: .white, fill: .black).luminanceToAlpha() }
            .frame(width: (height - height / 28.8 * 5) * 0.75 + height / 28.8 * 5, height: height)
    }
}

/// The small mark with the name beside it, for headers.
struct DWLockup: View {
    var color = DW.ink
    var fill = DW.white
    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                DWLetterD().stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                    .frame(width: 8.5, height: 11)
                DWLetterD().fill(color).frame(width: 3.4, height: 4.6).offset(x: -0.6)
            }
            .frame(width: 11, height: 13)
            Text("DEPTHWIRE")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(1.9)
                .foregroundStyle(color)
        }
    }
}

/// Tells what's inside whether the pointer is over it. Never true for something disabled.
struct DWHover<Content: View>: View {
    @ViewBuilder var content: (Bool) -> Content
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        content(hovering && isEnabled)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// A square button: filled when it's the main thing to press, outlined otherwise.
struct DWButtonStyle: ButtonStyle {
    var tone = DWTone.plain
    var filled = true
    var large = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        DWHover { over in
            // pointed at: a filled button turns orange, an outlined one fills in
            let solid = filled || over
            let back = filled && over ? (tone.fill == DW.signal ? DW.white : DW.signal) : tone.on
            configuration.label
                .font(.system(size: large ? 15 : 13, weight: .medium))
                .foregroundStyle(filled && over ? DW.ink : solid ? tone.fill : tone.on)
                .padding(.horizontal, large ? 16 : 11)
                .padding(.vertical, large ? 15 : 8)
                .frame(maxWidth: large ? .infinity : nil)
                .background { Rectangle().fill(solid ? back : Color.clear) }
                .overlay(Rectangle().strokeBorder(tone.on, lineWidth: filled ? 0 : 1.5))
                .contentShape(Rectangle())
                .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.7 : 1)
        }
    }
}

/// A button that is only words: underlined while pointed at.
struct DWTextButtonStyle: ButtonStyle {
    var color = DW.ink
    func makeBody(configuration: Configuration) -> some View {
        DWHover { over in
            configuration.label
                .padding(.vertical, 4)
                .overlay(alignment: .bottom) { Rectangle().fill(over ? color : .clear).frame(height: 1) }
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}

/// A row of square choices with the chosen one filled.
struct DWSegment<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var tone = DWTone.plain

    var body: some View {
        HStack(spacing: -1) {
            ForEach(options.indices, id: \.self) { i in
                let chosen = options[i].0 == selection
                Button { selection = options[i].0 } label: {
                    DWHover { over in
                        Text(options[i].1.uppercased())
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .tracking(0.5)
                            .foregroundStyle(chosen ? tone.fill : tone.on)
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(chosen ? tone.on : over ? DW.signal : Color.clear)
                            .overlay(Rectangle().strokeBorder(tone.on, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

extension DWSegment where Value == Bool {
    /// On / Off.
    init(isOn: Binding<Bool>, tone: DWTone = .plain) {
        self.init(options: [(true, "On"), (false, "Off")], selection: isOn, tone: tone)
    }
}

/// A label on the left and its reading on the right, with a line under it.
struct DWFact: View {
    let label: String
    let value: String
    var tone = DWTone.plain
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                DWLabel(label, color: tone.on)
                Spacer(minLength: 8)
                Text(value)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tone.on)
                    .lineLimit(1)
            }
            .padding(.vertical, 7)
            DWHairline(color: tone.on)
        }
    }
}

/// Wi-Fi and Ethernet side by side. The one in use is filled. Both apps word these the same.
struct DWConnection: View {
    enum Use { case wifi, ethernet, none }
    var inUse: Use
    /// Whether depth is moving over the one in use, or it's only the network the device is on.
    var carrying: Bool
    var tone = DWTone.plain

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DWLabel("Connection", color: tone.on)
            HStack(spacing: -1) {
                tile("wifi", "Wi-Fi", chosen: inUse == .wifi,
                     detail: inUse == .wifi ? (carrying ? "In use" : "Default")
                         : inUse == .ethernet ? "Standby" : "Not joined")
                tile("cable.connector", "Ethernet", chosen: inUse == .ethernet,
                     detail: inUse == .ethernet ? (carrying ? "In use" : "Plugged in")
                         : inUse == .wifi ? "Plug in a cable" : "Not plugged in")
            }
            Text("Phone and Mac must both use the same one.")
                .font(.system(size: 10.5))
                .foregroundStyle(tone.on.opacity(0.75))
        }
    }

    private func tile(_ symbol: String, _ name: String, chosen: Bool, detail: String) -> some View {
        let front = chosen ? tone.fill : tone.on
        return HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                DWLabel(name, color: front, opacity: 1)
                Text(detail).font(.system(size: 10.5)).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(front)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(chosen ? tone.on : Color.clear)
        .overlay(Rectangle().strokeBorder(tone.on, lineWidth: 1))
    }
}

/// Corner marks over the depth picture, like a viewfinder.
struct DWBrackets: View {
    var color = Color.white
    var arm: CGFloat = 16
    var body: some View {
        GeometryReader { geo in
            Path { path in
                let w = geo.size.width, h = geo.size.height
                for (x, y, dx, dy) in [(0, 0, 1, 1), (w, 0, -1, 1), (0, h, 1, -1), (w, h, -1, -1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                    path.move(to: CGPoint(x: x + dx * arm, y: y))
                    path.addLine(to: CGPoint(x: x, y: y))
                    path.addLine(to: CGPoint(x: x, y: y + dy * arm))
                }
            }
            .stroke(color, lineWidth: 2)
        }
        .allowsHitTesting(false)
    }
}

/// A small dark pill for notes over the picture.
struct DWPill: View {
    let text: String
    var symbol: String?
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .medium)) }
            Text(text).font(.system(size: 11, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
    }
}
