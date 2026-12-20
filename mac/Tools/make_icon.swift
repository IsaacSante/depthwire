// Draws the DepthWire app icon: the letter D as three parallel lines on a plain tile.
// Usage: swift make_icon.swift <output.png> <mac|ios>
//   mac: light rounded tile with margin and shadow, per the macOS icon grid
//   ios: dark full-bleed square with no transparency (iOS applies its own mask)
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let outputPath = args[1]
let isMac = args.count > 2 && args[2] == "mac"
let size: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!

let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: (isMac ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let ink = color(0x0B0B0B), white = color(0xF6F5F1)
let background = isMac ? white : ink
let line = isMac ? ink : white

// Tile.
let tile: CGRect = isMac ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: size, height: size)
let tilePath = isMac
    ? CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    : CGPath(rect: tile, transform: nil)
if isMac { context.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35)) }
context.addPath(tilePath)
context.setFillColor(background)
context.fillPath()
context.setShadow(offset: .zero, blur: 0, color: nil)

// The D: one skeleton line, stroked three times (wide, narrower in the background colour, thin),
// which leaves three parallel lines.
let cap = tile.width * 0.42            // height of the letter's middle line
let unit = cap * 0.042                 // one line or one gap
let left = tile.midX - cap * 0.375, bottom = tile.midY - cap / 2
let letter = CGMutablePath()
letter.move(to: CGPoint(x: left, y: bottom + cap))
letter.addLine(to: CGPoint(x: left + cap * 0.25, y: bottom + cap))
letter.addArc(center: CGPoint(x: left + cap * 0.25, y: bottom + cap / 2), radius: cap / 2,
              startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
letter.addLine(to: CGPoint(x: left, y: bottom))
letter.closeSubpath()

context.setLineJoin(.round)
for (width, stroke) in [(5, line), (3, background), (1, line)] as [(CGFloat, CGColor)] {
    context.addPath(letter)
    context.setLineWidth(unit * width)
    context.setStrokeColor(stroke)
    context.strokePath()
}

let image = context.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outputPath))
