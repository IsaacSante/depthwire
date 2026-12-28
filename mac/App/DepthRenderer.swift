import Accelerate
import CoreGraphics
import CoreVideo
import Foundation

/// Turns millimeter depth into the camera's final 16:9 BGRA frame.
/// Not thread-safe: use from one queue.
final class DepthRenderer {
    enum Palette: String, CaseIterable, Identifiable {
        case turbo = "Rainbow"
        case grayscale = "Grayscale"
        var id: Self { self }
    }

    enum Framing: String, CaseIterable, Identifiable {
        case fit = "Fit"   // whole depth image, black bars
        case fill = "Fill" // fills the frame, crops the edges
        var id: Self { self }
    }

    var nearMeters: Float = 0.2
    var farMeters: Float = 5.0
    var framing: Framing = .fill
    /// Fill only: how big the phone's picture is drawn. 1 just fills the frame, 2 is twice that, and
    /// under 1 leaves black around it. The shifts slide it across what's cut off, -1…1 (0 centred, +y down).
    var cropZoom: Float = 1
    var cropShiftX: Float = 0
    var cropShiftY: Float = 0
    /// How much of each side of the finished picture is blacked out, 0…1 of its width or height.
    var edges = Edges()
    struct Edges: Equatable {
        var left: Float = 0, right: Float = 0, top: Float = 0, bottom: Float = 0
        var isEmpty: Bool { left <= 0 && right <= 0 && top <= 0 && bottom <= 0 }
    }
    /// Mirror the picture other apps get, left to right and/or top to bottom.
    var flipX = false
    var flipY = false
    /// The size of the picture other apps get: one of `CameraConstants.sizes`, or a custom one.
    var outputSize = (width: Int(CameraConstants.output.width), height: Int(CameraConstants.output.height)) {
        didSet { if oldValue != outputSize { makePool() } }
    }
    /// With player labels: tint each player its own color instead of the depth palette.
    var playerColors = false
    var palette: Palette = .turbo {
        didSet { lut = Self.makeLUT(palette) }
    }

    /// With player labels: round the stair-stepped edge of each player off when the small
    /// depth picture is scaled up to the output size.
    var smoothEdges = true

    private var lut = DepthRenderer.makeLUT(.turbo)
    private var small = [UInt8]()
    /// Which pixels of `small` belong to a player: 255 or 0, at the depth map's resolution.
    private var smallMask = [UInt8]()
    /// Scratch for `smallMask` scaled up to the output and softened.
    private var bigMask = [UInt8]()
    private var bigMaskScratch = [UInt8]()
    /// Turns the softened mask back into a crisp edge a few pixels wide.
    private static let edgeTable: [UInt8] = (0..<256).map { UInt8(min(max(($0 - 96) * 4, 0), 255)) }
    private var pool: CVPixelBufferPool?

    init() { makePool() }

    private func makePool() {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: outputSize.width,
            kCVPixelBufferHeightKey as String: outputSize.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        pool = nil
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    }

    /// The part of a `width`×`height` depth picture that Fill keeps, in its pixels.
    static func cropRect(width: Int, height: Int, zoom: Float, shiftX: Float, shiftY: Float,
                         output: (width: Int, height: Int)) -> (x: Int, y: Int, w: Int, h: Int) {
        let outWidth = Double(output.width), outHeight = Double(output.height)
        let fillScale = max(outWidth / Double(width), outHeight / Double(height)) * Double(max(zoom, 0.1))
        let w = max(2, min(width, Int((outWidth / fillScale).rounded())))
        let h = max(2, min(height, Int((outHeight / fillScale).rounded())))
        let x = Int((Double(width - w) / 2 * Double(1 + min(max(shiftX, -1), 1))).rounded())
        let y = Int((Double(height - h) / 2 * Double(1 + min(max(shiftY, -1), 1))).rounded())
        return (x, y, w, h)
    }

    /// Where the kept part of the depth picture goes in the output: all of it, or less when zoomed out.
    static func placement(of crop: (x: Int, y: Int, w: Int, h: Int), width: Int, height: Int, zoom: Float,
                          output: (width: Int, height: Int)) -> (x: Int, y: Int, w: Int, h: Int) {
        let scale = max(Double(output.width) / Double(width), Double(output.height) / Double(height)) * Double(max(zoom, 0.1))
        // a side that is cut fills the frame exactly; a side that isn't keeps its own size
        let w = crop.w < width ? output.width : max(1, min(output.width, Int((Double(width) * scale).rounded())))
        let h = crop.h < height ? output.height : max(1, min(output.height, Int((Double(height) * scale).rounded())))
        return ((output.width - w) / 2, (output.height - h) / 2, w, h)
    }

    /// The part of the phone's own picture that ends up in the output, 0…1 of its width and height,
    /// for the outline in the corner view.
    static func keptPart(width: Int, height: Int, framing: Framing, zoom: Float, shiftX: Float, shiftY: Float,
                         edges: Edges, flipX: Bool, flipY: Bool, output: (width: Int, height: Int)) -> CGRect {
        // Fit is the zoom at which the whole picture just fits
        let sx = Double(output.width) / Double(width), sy = Double(output.height) / Double(height)
        let zoom = framing == .fit ? Float(min(sx, sy) / max(sx, sy)) : zoom
        let src = cropRect(width: width, height: height, zoom: zoom, shiftX: shiftX, shiftY: shiftY, output: output)
        let dst = placement(of: src, width: width, height: height, zoom: zoom, output: output)
        // the edges are cut from the finished picture, so a mirrored one swaps them
        let left = flipX ? edges.right : edges.left, right = flipX ? edges.left : edges.right
        let top = flipY ? edges.bottom : edges.top, bottom = flipY ? edges.top : edges.bottom
        func span(_ low: Float, _ high: Float, _ out: Int, _ d: (Int, Int), _ s: (Int, Int), _ size: Int) -> (Double, Double) {
            let a = max(Double(low) * Double(out), Double(d.0)), b = min(Double(out) * (1 - Double(high)), Double(d.0 + d.1))
            let k = Double(s.1) / Double(d.1)
            let from = (Double(s.0) + (a - Double(d.0)) * k) / Double(size)
            return (from, max(0, (b - a) * k / Double(size)))
        }
        let x = span(left, right, output.width, (dst.x, dst.w), (src.x, src.w), width)
        let y = span(top, bottom, output.height, (dst.y, dst.h), (src.y, src.h), height)
        return CGRect(x: x.0, y: y.0, width: x.1, height: y.1)
    }

    /// The phone's whole picture for setting up, never sent to other apps: in range in the palette,
    /// too near hatched red, too far hatched blue, the hidden room hatched grey, no reading black.
    func overview(millimeters: Data, labels: [UInt8]?, width: Int, height: Int) -> CGImage? {
        colorize(millimeters, labels: labels, width: width, height: height, markers: true)
        guard let provider = CGDataProvider(data: Data(small) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Returns the final camera frame and, if asked, a CGImage of that same frame.
    /// `labels`, when given, is one byte per depth pixel: 0 = background (drawn black),
    /// 1… = player index.
    func render(millimeters: Data, labels: [UInt8]?, width: Int, height: Int, makePreview: Bool) -> (CVPixelBuffer?, CGImage?) {
        let cutOut = smoothEdges && labels != nil
        colorize(millimeters, labels: labels, width: width, height: height, cutOut: cutOut)
        if flipX || flipY { flipSmall(width: width, height: height) }

        var output: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) }
        guard let output else { return (nil, nil) }

        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }

        let base = CVPixelBufferGetBaseAddress(output)!
        let rowBytes = CVPixelBufferGetBytesPerRow(output)
        let outWidth = CVPixelBufferGetWidth(output), outHeight = CVPixelBufferGetHeight(output)
        var whole = vImage_Buffer(data: base, height: vImagePixelCount(outHeight),
                                  width: vImagePixelCount(outWidth), rowBytes: rowBytes)
        vImageBufferFill_ARGB8888(&whole, [0, 0, 0, 255], vImage_Flags(kvImageNoFlags))

        // The part of the depth picture that is drawn, and where in the output it goes.
        var srcRect = (x: 0, y: 0, w: width, h: height)
        var dstRect = (x: 0, y: 0, w: outWidth, h: outHeight)
        small.withUnsafeMutableBytes { smallBytes in
            let fitScale = min(Double(outWidth) / Double(width), Double(outHeight) / Double(height))
            var src: vImage_Buffer
            var dst: vImage_Buffer
            switch framing {
            case .fit:
                // Whole source into a centered sub-rect of the output.
                let w = Int(Double(width) * fitScale), h = Int(Double(height) * fitScale)
                let x = (outWidth - w) / 2, y = (outHeight - h) / 2
                src = vImage_Buffer(data: smallBytes.baseAddress, height: vImagePixelCount(height),
                                    width: vImagePixelCount(width), rowBytes: width * 4)
                dst = vImage_Buffer(data: base + y * rowBytes + x * 4, height: vImagePixelCount(h),
                                    width: vImagePixelCount(w), rowBytes: rowBytes)
                dstRect = (x, y, w, h)
            case .fill:
                // A crop of the source into the whole output, or into the middle of it when zoomed out.
                var (x, y, w, h) = Self.cropRect(width: width, height: height, zoom: cropZoom, shiftX: cropShiftX, shiftY: cropShiftY,
                                                 output: (outWidth, outHeight))
                dstRect = Self.placement(of: (x, y, w, h), width: width, height: height, zoom: cropZoom, output: (outWidth, outHeight))
                // the picture was mirrored before cropping, so the kept part moves with it
                if flipX { x = width - x - w }
                if flipY { y = height - y - h }
                srcRect = (x, y, w, h)
                src = vImage_Buffer(data: smallBytes.baseAddress! + (y * width + x) * 4, height: vImagePixelCount(h),
                                    width: vImagePixelCount(w), rowBytes: width * 4)
                dst = vImage_Buffer(data: base + dstRect.y * rowBytes + dstRect.x * 4, height: vImagePixelCount(dstRect.h),
                                    width: vImagePixelCount(dstRect.w), rowBytes: rowBytes)
            }
            vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageNoFlags))
        }
        if cutOut {
            cutOutPlayers(from: srcRect, sourceWidth: width, into: dstRect, base: base, rowBytes: rowBytes)
        }

        if !edges.isEmpty { blackOutEdges(base: base, rowBytes: rowBytes, width: outWidth, height: outHeight) }

        var preview: CGImage?
        if makePreview {
            let data = Data(bytes: base, count: rowBytes * outHeight)
            if let provider = CGDataProvider(data: data as CFData) {
                preview = CGImage(width: outWidth, height: outHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                      | CGImageAlphaInfo.noneSkipFirst.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
        }
        return (output, preview)
    }

    private func blackOutEdges(base: UnsafeMutableRawPointer, rowBytes: Int, width: Int, height: Int) {
        func pixels(_ part: Float, _ size: Int) -> Int { min(size, max(0, Int((Float(size) * part).rounded()))) }
        func black(x: Int, y: Int, w: Int, h: Int) {
            guard w > 0, h > 0 else { return }
            var area = vImage_Buffer(data: base + y * rowBytes + x * 4, height: vImagePixelCount(h),
                                     width: vImagePixelCount(w), rowBytes: rowBytes)
            vImageBufferFill_ARGB8888(&area, [0, 0, 0, 255], vImage_Flags(kvImageNoFlags))
        }
        let left = pixels(edges.left, width), right = pixels(edges.right, width)
        let top = pixels(edges.top, height), bottom = pixels(edges.bottom, height)
        black(x: 0, y: 0, w: left, h: height)
        black(x: width - right, y: 0, w: right, h: height)
        black(x: 0, y: 0, w: width, h: top)
        black(x: 0, y: height - bottom, w: width, h: bottom)
    }

    /// Blacks out everything in the scaled-up picture that isn't a player, along a smooth edge.
    /// The colours were scaled up with the players' colours spread past their edges, so this
    /// is where the outline is decided: the mask is scaled, softened, then tightened again,
    /// which turns the blocky steps of the small depth picture into a clean curve.
    private func cutOutPlayers(from src: (x: Int, y: Int, w: Int, h: Int), sourceWidth: Int,
                               into dst: (x: Int, y: Int, w: Int, h: Int), base: UnsafeMutableRawPointer, rowBytes: Int) {
        let count = dst.w * dst.h
        if bigMask.count != count {
            bigMask = [UInt8](repeating: 0, count: count)
            bigMaskScratch = [UInt8](repeating: 0, count: count)
        }
        // soften over about three depth pixels: wide enough to turn their steps into a curve
        let kernel = UInt32(max(3, Int(Double(dst.w) / Double(src.w) * 3)) | 1)
        let flags = vImage_Flags(kvImageNoFlags)
        smallMask.withUnsafeMutableBytes { smallBytes in
            bigMask.withUnsafeMutableBytes { bigBytes in
                bigMaskScratch.withUnsafeMutableBytes { scratchBytes in
                    var small = vImage_Buffer(data: smallBytes.baseAddress! + src.y * sourceWidth + src.x,
                                              height: vImagePixelCount(src.h), width: vImagePixelCount(src.w), rowBytes: sourceWidth)
                    var big = vImage_Buffer(data: bigBytes.baseAddress, height: vImagePixelCount(dst.h),
                                            width: vImagePixelCount(dst.w), rowBytes: dst.w)
                    var scratch = vImage_Buffer(data: scratchBytes.baseAddress, height: vImagePixelCount(dst.h),
                                                width: vImagePixelCount(dst.w), rowBytes: dst.w)
                    vImageScale_Planar8(&small, &big, nil, flags)
                    vImageTentConvolve_Planar8(&big, &scratch, nil, 0, 0, kernel, kernel, 0, vImage_Flags(kvImageEdgeExtend))
                    vImageTableLookUp_Planar8(&scratch, &big, Self.edgeTable, flags)

                    // the mask goes in as alpha, the colours are multiplied by it, then alpha is made solid again
                    var picture = vImage_Buffer(data: base + dst.y * rowBytes + dst.x * 4, height: vImagePixelCount(dst.h),
                                                width: vImagePixelCount(dst.w), rowBytes: rowBytes)
                    vImageOverwriteChannels_ARGB8888(&big, &picture, &picture, 0x1, flags)
                    vImagePremultiplyData_RGBA8888(&picture, &picture, flags)
                    vImageOverwriteChannelsWithScalar_ARGB8888(255, &picture, &picture, 0x1, flags)
                }
            }
        }
    }

    /// Mirrors `small` in place.
    private func flipSmall(width: Int, height: Int) {
        if smallMask.count == width * height {
            if flipX {
                for row in 0..<height {
                    var a = row * width, b = row * width + width - 1
                    while a < b { smallMask.swapAt(a, b); a += 1; b -= 1 }
                }
            }
            if flipY {
                for row in 0..<(height / 2) {
                    let a = row * width, b = (height - 1 - row) * width
                    for column in 0..<width { smallMask.swapAt(a + column, b + column) }
                }
            }
        }
        small.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt32.self)
            if flipX {
                for row in 0..<height {
                    var a = row * width, b = row * width + width - 1
                    while a < b { pixels.swapAt(a, b); a += 1; b -= 1 }
                }
            }
            if flipY {
                for row in 0..<(height / 2) {
                    let a = row * width, b = (height - 1 - row) * width
                    for column in 0..<width { pixels.swapAt(a + column, b + column) }
                }
            }
        }
    }

    /// Fills `small` with BGRA colors at the depth map's own resolution. With `cutOut`, it
    /// also fills `smallMask` with which pixels are players, and spreads the players' colours
    /// a few pixels past their edges, so the edge can be cut afterwards without a dark fringe.
    private func colorize(_ millimeters: Data, labels: [UInt8]?, width: Int, height: Int, markers: Bool = false,
                          cutOut: Bool = false) {
        let count = width * height
        if small.count != count * 4 { small = [UInt8](repeating: 255, count: count * 4) }
        if cutOut, smallMask.count != count { smallMask = [UInt8](repeating: 0, count: count) }
        // 255 = a real colour, 0 = nothing drawn yet, 1… = filled in by that spreading pass
        var painted = cutOut ? [UInt8](repeating: 0, count: count) : []

        let near = nearMeters * 1000
        let far = max(farMeters * 1000, near + 1)
        let scale = Float(lut.count - 1) / (far - near)
        let tintPlayers = playerColors && labels != nil

        millimeters.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: UInt16.self)
            small.withUnsafeMutableBufferPointer { dst in
                lut.withUnsafeBufferPointer { lut in
                    for i in 0..<count {
                        let mm = Float(UInt16(littleEndian: src[i]))
                        let color: UInt32
                        let player = labels?[i] ?? 0
                        // diagonal stripes for what's being left out, in the setup overview only
                        let stripe: Float = markers && ((i % width + i / width) / 3) % 2 == 0 ? 1 : 0.6
                        if cutOut {
                            // a player's pixel with no reading still belongs to the player: it gets
                            // its colour from its neighbours below
                            let inRange = mm >= near && mm <= far
                            smallMask[i] = player != 0 && (mm == 0 || inRange) ? 255 : 0
                            painted[i] = player != 0 && inRange ? 255 : 0
                        }
                        if mm == 0 {
                            color = 0xFF00_0000 // no reading: black
                        } else if mm < near || mm > far {
                            // outside the chosen distances: empty for other apps
                            color = !markers ? 0xFF00_0000 : Self.shade(mm < near ? 0xC0262A : 0x2A46B8, by: stripe)
                        } else if labels != nil && player == 0 {
                            color = !markers ? 0xFF00_0000 : Self.shade(0x4A4A4A, by: stripe) // the hidden room
                        } else if tintPlayers {
                            // Player hue, brighter when nearer.
                            let nearness = (far - min(max(mm, near), far)) / (far - near)
                            color = Self.shade(Self.playerPalette[Int(player - 1) % Self.playerPalette.count],
                                               by: 0.35 + 0.65 * nearness)
                        } else {
                            // Near maps to the top of the palette (red / white).
                            let t = Int(((far - min(max(mm, near), far)) * scale).rounded())
                            color = lut[t]
                        }
                        dst[i * 4 + 0] = UInt8(color & 0xFF)         // B
                        dst[i * 4 + 1] = UInt8((color >> 8) & 0xFF)  // G
                        dst[i * 4 + 2] = UInt8((color >> 16) & 0xFF) // R
                        dst[i * 4 + 3] = 255                         // A
                    }
                }
            }
        }
        guard cutOut else { return }
        // Spread each player's colours outward a few pixels, one ring per pass.
        for pass in UInt8(1)...4 {
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    guard painted[i] == 0 else { continue }
                    func ready(_ j: Int) -> Bool { painted[j] == 255 || (painted[j] != 0 && painted[j] < pass) }
                    let from: Int
                    if x > 0, ready(i - 1) { from = i - 1 }
                    else if x < width - 1, ready(i + 1) { from = i + 1 }
                    else if y > 0, ready(i - width) { from = i - width }
                    else if y < height - 1, ready(i + width) { from = i + width }
                    else { continue }
                    small[i * 4] = small[from * 4]
                    small[i * 4 + 1] = small[from * 4 + 1]
                    small[i * 4 + 2] = small[from * 4 + 2]
                    painted[i] = pass
                }
            }
        }
    }

    /// Distinct 0xRRGGBB colors for players 1…6.
    private static let playerPalette: [UInt32] = [0x4FC3F7, 0xFFB74D, 0x81C784, 0xF06292, 0xBA68C8, 0xFFF176]

    private static func shade(_ rgb: UInt32, by factor: Float) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 { UInt32(Float((rgb >> shift) & 0xFF) * factor) << shift }
        return 0xFF00_0000 | channel(16) | channel(8) | channel(0)
    }

    /// 1024-entry 0xAARRGGBB lookup table, index 0 = far, last = near.
    private static func makeLUT(_ palette: Palette) -> [UInt32] {
        (0..<1024).map { i in
            let x = Double(i) / 1023
            let (r, g, b): (Double, Double, Double)
            switch palette {
            case .grayscale:
                (r, g, b) = (x, x, x)
            case .turbo:
                // Google's polynomial approximation of the Turbo colormap; x = 1 is red.
                r = 0.13572138 + x * (4.61539260 + x * (-42.66032258 + x * (132.13108234 + x * (-152.94239396 + x * 59.28637943))))
                g = 0.09140261 + x * (2.19418839 + x * (4.84296658 + x * (-14.18503333 + x * (4.27729857 + x * 2.82956604))))
                b = 0.10667330 + x * (12.64194608 + x * (-60.58204836 + x * (110.36276771 + x * (-89.90310912 + x * 27.34824973))))
            }
            func byte(_ v: Double) -> UInt32 { UInt32(max(0, min(1, v)) * 255) }
            return 0xFF00_0000 | byte(r) << 16 | byte(g) << 8 | byte(b)
        }
    }
}
