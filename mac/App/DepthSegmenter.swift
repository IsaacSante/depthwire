import Accelerate
import Foundation

/// Kinect-style player segmentation from depth alone, so it works in the dark.
///
/// 1. Capture the empty scene's depth as a background (the phone must stay still).
///    One capture is several passes in a row, and every pass, in this capture or a later
///    one, adds to what is known: the nearest the empty room has read at each pixel is
///    kept, so depth noise that got through after one pass is gone after the next.
/// 2. Pixels noticeably closer than the background are foreground. "Noticeably" is the
///    threshold plus a margin of its own for each pixel: how much that pixel, and the
///    ones touching it, wandered while the room was empty.
/// 3. Open the mask (erode, then dilate) to remove speckle, and fill small holes.
/// 4. Label connected blobs as players 1…`maxPlayers`, and keep each player's index stable
///    from frame to frame by matching blob centroids. A blob only counts as a player if
///    part of it is clearly in front of the room, it is big enough for how far away it
///    is, and it has lasted a few frames: noise fails at least one of the three.
/// 5. Optionally keep adapting the background wherever no player is found: depth
///    that got farther (something left) is taken in quickly, depth that got nearer
///    (something arrived and stayed) fades in slowly, so it stops counting as a person.
///
/// Not thread-safe: use from one queue.
final class DepthSegmenter {
    enum BackgroundState: Equatable {
        case none
        case capturing(progress: Double)
        case ready(width: Int, height: Int)
    }

    static let maxPlayers = 6

    var thresholdMillimeters = 150
    /// The smallest blob kept, in pixels, for something 2 m away. Nearer things have to be
    /// bigger and farther things may be smaller, as a person's size in the picture changes.
    var minBlobPixels = 300
    /// A blob needs a core this much farther in front of the room than the threshold asks.
    /// The rest of it only has to pass the threshold, so hands and feet near a wall stay
    /// attached, while noise, which hovers just past the threshold, never gets started.
    var coreMillimeters = 120
    var minCorePixels = 12
    /// Holes this small or smaller, fully inside a blob, are filled.
    var maxHolePixels = 120
    /// A blob is shown once it has been there this many frames in a row.
    var persistFrames = 3
    var adaptBackground = true
    /// Per-frame blend toward newly revealed (farther) background, and toward new
    /// static objects (nearer). At 60 fps, 0.002 absorbs a new object in roughly 10 s.
    var revealRate: Float = 0.2
    var absorbRate: Float = 0.002

    private(set) var backgroundState = BackgroundState.none

    /// The empty room's depth in millimetres; 0 where it has never given a reading.
    private var background: [Float] = []
    /// The nearest the empty room has read at each pixel, over every pass so far.
    private var nearest: [Float] = []
    /// How much nearer than `background` a reading has to be, before the threshold, to count.
    private var margin: [Float] = []
    private var backgroundWidth = 0
    private var backgroundHeight = 0

    /// One capture is this many passes of this many frames: about 3 s at 60 fps, 6 s at 30.
    static let passesPerCapture = 4
    static let framesPerPass = 45
    /// An empty room that reads this much nearer or farther than the recorded one has
    /// changed there (furniture moved), so the new reading replaces the old instead of
    /// refining it.
    private let changedMillimeters: Float = 150

    private var passSum: [UInt32] = []
    private var passSumSquares: [Double] = []
    private var passMin: [UInt16] = []
    private var passCount: [UInt16] = []
    private var passFrames = 0
    private var passesDone = 0

    /// Previous frame's player centroids, by player index.
    private var previousCentroids: [UInt8: (x: Double, y: Double)] = [:] {
        didSet { if previousCentroids.isEmpty { ages = [:] } }
    }
    /// How many frames in a row each player index has been found.
    private var ages: [UInt8: Int] = [:]

    /// Forgets the recorded empty room.
    func clearBackground() {
        background = []
        nearest = []
        margin = []
        backgroundWidth = 0
        backgroundHeight = 0
        previousCentroids = [:]
        backgroundState = .none
    }

    /// The recorded empty room as a file: "DWR2", width and height (UInt16 LE), then the
    /// room and each pixel's margin, both Float32 millimetres.
    func exportBackground() -> Data? {
        guard case .ready = backgroundState else { return nil }
        var data = Data("DWR2".utf8)
        for value in [UInt16(backgroundWidth), UInt16(backgroundHeight)] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        background.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        margin.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        return data
    }

    /// Restores a room saved by `exportBackground`. Returns false if the file isn't one.
    @discardableResult
    func importBackground(_ data: Data) -> Bool {
        // "DWR1" is the older file: the room alone, with no margins.
        let hasMargin = data.prefix(4) == Data("DWR2".utf8)
        guard data.count > 8, hasMargin || data.prefix(4) == Data("DWR1".utf8) else { return false }
        let width = Int(data[4]) | Int(data[5]) << 8, height = Int(data[6]) | Int(data[7]) << 8
        let count = width * height
        guard width > 0, height > 0, data.count == 8 + count * 4 * (hasMargin ? 2 : 1) else { return false }
        let values = data.dropFirst(8).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        background = Array(values[0..<count])
        margin = hasMargin ? Array(values[count...]) : [Float](repeating: 0, count: count)
        nearest = zip(background, margin).map { $0 == 0 ? 0 : max(1, $0 - $1) }
        backgroundWidth = width
        backgroundHeight = height
        previousCentroids = [:]
        backgroundState = .ready(width: width, height: height)
        return true
    }

    /// Starts a capture of the empty room. It adds to the room already recorded, if there
    /// is one: call `clearBackground` first to start from nothing.
    func beginBackgroundCapture() {
        passesDone = 0
        resetPass(count: 0)
        backgroundState = .capturing(progress: 0)
    }

    /// Feeds one frame. Returns per-pixel player labels (0 = background) once a background
    /// matching this frame's size exists; nil otherwise.
    func process(_ millimeters: Data, width: Int, height: Int) -> [UInt8]? {
        let count = width * height
        let depth = millimeters.withUnsafeBytes { raw in
            raw.bindMemory(to: UInt16.self).map { UInt16(littleEndian: $0) }
        }

        if case .capturing = backgroundState {
            accumulateBackground(depth, width: width, height: height)
            return nil
        }
        guard case .ready = backgroundState, width == backgroundWidth, height == backgroundHeight else { return nil }

        // Foreground: a reading noticeably closer than the background, or anywhere the
        // background had no reading (e.g. it was out of the LiDAR's range).
        var mask = [UInt8](repeating: 0, count: count)
        var core = [Bool](repeating: false, count: count)
        let threshold = Float(thresholdMillimeters)
        let coreThreshold = threshold + Float(coreMillimeters)
        for i in 0..<count {
            let d = Float(depth[i])
            guard d > 0 else { continue }
            let b = background[i]
            if b == 0 {
                // the empty room never read here, so a reading is something real
                mask[i] = 255
                core[i] = true
            } else {
                let inFront = b - margin[i] - d
                if inFront > threshold { mask[i] = 255; core[i] = inFront > coreThreshold }
            }
        }

        open(&mask, width: width, height: height)
        fillHoles(&mask, width: width, height: height)
        let (shown, found) = label(mask, core: core, depth: depth, width: width, height: height)
        // blobs still too new to show are not the room either
        if adaptBackground { adapt(depth, labels: found) }
        return shown
    }

    private func adapt(_ depth: [UInt16], labels: [UInt8]) {
        for i in 0..<depth.count where labels[i] == 0 && depth[i] > 0 {
            let d = Float(depth[i])
            let b = background[i]
            if b == 0 {
                background[i] = d
            } else if d > b {
                background[i] = b + (d - b) * revealRate
            } else {
                background[i] = b + (d - b) * absorbRate
            }
        }
    }

    // MARK: - Background

    private func resetPass(count: Int) {
        passSum = [UInt32](repeating: 0, count: count)
        passSumSquares = [Double](repeating: 0, count: count)
        passMin = [UInt16](repeating: .max, count: count)
        passCount = [UInt16](repeating: 0, count: count)
        passFrames = 0
    }

    private func accumulateBackground(_ depth: [UInt16], width: Int, height: Int) {
        let count = width * height
        if backgroundWidth != width || backgroundHeight != height || background.count != count {
            // Nothing recorded yet at this size (or the phone rotated): what was known is no use.
            background = [Float](repeating: 0, count: count)
            nearest = [Float](repeating: 0, count: count)
            margin = [Float](repeating: 0, count: count)
            backgroundWidth = width
            backgroundHeight = height
            passesDone = 0
            resetPass(count: count)
        } else if passSum.count != count {
            resetPass(count: count)
        }
        for i in 0..<count where depth[i] > 0 {
            let d = depth[i]
            passSum[i] += UInt32(d)
            passSumSquares[i] += Double(d) * Double(d)
            if d < passMin[i] { passMin[i] = d }
            passCount[i] += 1
        }
        passFrames += 1
        let total = Self.passesPerCapture * Self.framesPerPass
        backgroundState = .capturing(progress: Double(passesDone * Self.framesPerPass + passFrames) / Double(total))

        guard passFrames >= Self.framesPerPass else { return }
        mergePass()
        passesDone += 1
        resetPass(count: count)
        guard passesDone >= Self.passesPerCapture else { return }

        updateMargins(width: width, height: height)
        resetPass(count: 0)
        previousCentroids = [:]
        backgroundState = .ready(width: width, height: height)
    }

    /// Folds the pass just recorded into the room. Where the room reads about the same as
    /// before, the nearer of the two is kept, so every pass can only hide more. Where it
    /// reads clearly different, the scene changed there and the new reading wins.
    private func mergePass() {
        for i in 0..<passCount.count {
            // Two readings are enough to place a pixel that mostly gives none: knowing roughly
            // where it is beats showing it every time it flickers on.
            let n = Double(passCount[i])
            guard n >= 2 else { continue }
            let mean = Double(passSum[i]) / n
            let deviation = (passSumSquares[i] / n - mean * mean).squareRoot()
            // The nearest reading of the pass, and a little nearer still in step with how
            // much the pixel wanders. Even one stray near reading counts: it happened once
            // with the room empty, so it will happen again.
            let near = Float(max(Double(passMin[i]) - min(deviation.isNaN ? 0 : deviation, 30), 1))
            let b = background[i]
            if b == 0 || abs(Float(mean) - b) > changedMillimeters {
                background[i] = Float(mean)
                nearest[i] = near
            } else {
                background[i] = min(b, Float(mean))
                nearest[i] = min(nearest[i], near)
            }
        }
    }

    /// Each pixel's margin reaches the nearest reading of the empty room at that pixel or
    /// any pixel touching it, because depth edges wander by a pixel from frame to frame.
    private func updateMargins(width: Int, height: Int) {
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                guard background[i] > 0 else { margin[i] = 0; continue }
                var near = nearest[i]
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) {
                        let n = nearest[ny * width + nx]
                        if n > 0, n < near { near = n }
                    }
                }
                margin[i] = max(0, background[i] - near)
            }
        }
    }

    // MARK: - Cleanup

    /// Morphological opening with a 3x3 kernel: removes isolated pixels and thin noise.
    private func open(_ mask: inout [UInt8], width: Int, height: Int) {
        var scratch = [UInt8](repeating: 0, count: mask.count)
        mask.withUnsafeMutableBytes { maskBytes in
            scratch.withUnsafeMutableBytes { scratchBytes in
                var a = vImage_Buffer(data: maskBytes.baseAddress, height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: width)
                var b = vImage_Buffer(data: scratchBytes.baseAddress, height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: width)
                vImageMin_Planar8(&a, &b, nil, 0, 0, 3, 3, vImage_Flags(kvImageEdgeExtend))
                vImageMax_Planar8(&b, &a, nil, 0, 0, 3, 3, vImage_Flags(kvImageEdgeExtend))
            }
        }
    }

    /// Fills background regions that are closed in on all sides and small: gaps inside a
    /// body. A big enclosed gap (an arm on a hip) is left, because it is really empty.
    private func fillHoles(_ mask: inout [UInt8], width: Int, height: Int) {
        guard maxHolePixels > 0 else { return }
        var visited = [Bool](repeating: false, count: mask.count)
        var stack: [Int] = []
        var region: [Int] = []
        for start in 0..<mask.count where mask[start] == 0 && !visited[start] {
            region.removeAll(keepingCapacity: true)
            var open = false
            visited[start] = true
            stack.append(start)
            while let i = stack.popLast() {
                region.append(i)
                let x = i % width, y = i / width
                if x == 0 || y == 0 || x == width - 1 || y == height - 1 { open = true }
                if x > 0, mask[i - 1] == 0, !visited[i - 1] { visited[i - 1] = true; stack.append(i - 1) }
                if x < width - 1, mask[i + 1] == 0, !visited[i + 1] { visited[i + 1] = true; stack.append(i + 1) }
                if y > 0, mask[i - width] == 0, !visited[i - width] { visited[i - width] = true; stack.append(i - width) }
                if y < height - 1, mask[i + width] == 0, !visited[i + width] { visited[i + width] = true; stack.append(i + width) }
            }
            if !open && region.count <= maxHolePixels { for i in region { mask[i] = 255 } }
        }
    }

    // MARK: - Player labeling

    private struct Blob {
        var pixels: [Int]
        var centroid: (x: Double, y: Double)
    }

    /// Returns the players to show, and every blob found including ones too new to show.
    private func label(_ mask: [UInt8], core: [Bool], depth: [UInt16], width: Int, height: Int) -> (shown: [UInt8], found: [UInt8]) {
        var visited = [Bool](repeating: false, count: mask.count)
        var blobs: [Blob] = []
        var stack: [Int] = []

        for start in 0..<mask.count where mask[start] != 0 && !visited[start] {
            var pixels: [Int] = []
            var sumX = 0, sumY = 0, corePixels = 0, depthSum = 0, depthCount = 0
            visited[start] = true
            stack.append(start)
            while let i = stack.popLast() {
                pixels.append(i)
                let x = i % width, y = i / width
                sumX += x
                sumY += y
                if core[i] { corePixels += 1 }
                if depth[i] > 0 { depthSum += Int(depth[i]); depthCount += 1 }
                if x > 0, mask[i - 1] != 0, !visited[i - 1] { visited[i - 1] = true; stack.append(i - 1) }
                if x < width - 1, mask[i + 1] != 0, !visited[i + 1] { visited[i + 1] = true; stack.append(i + 1) }
                if y > 0, mask[i - width] != 0, !visited[i - width] { visited[i - width] = true; stack.append(i - width) }
                if y < height - 1, mask[i + width] != 0, !visited[i + width] { visited[i + width] = true; stack.append(i + width) }
            }
            // The same thing covers a quarter of the pixels at twice the distance.
            let meters = depthCount > 0 ? max(0.5, Double(depthSum) / Double(depthCount) / 1000) : 2
            let smallest = min(max(Double(minBlobPixels) * 4 / (meters * meters), Double(minBlobPixels) / 4), Double(minBlobPixels) * 4)
            if Double(pixels.count) >= smallest, corePixels >= min(minCorePixels, pixels.count) {
                let n = Double(pixels.count)
                blobs.append(Blob(pixels: pixels, centroid: (Double(sumX) / n, Double(sumY) / n)))
            }
        }

        blobs.sort { $0.pixels.count > $1.pixels.count }
        blobs = Array(blobs.prefix(Self.maxPlayers))

        // Keep indices stable: reuse the index of the nearest previous player within reach.
        let maxJump = Double(max(width, height)) / 6
        var shown = [UInt8](repeating: 0, count: mask.count)
        var found = [UInt8](repeating: 0, count: mask.count)
        var used = Set<UInt8>()
        var centroids: [UInt8: (x: Double, y: Double)] = [:]
        var newAges: [UInt8: Int] = [:]
        for blob in blobs {
            let match = previousCentroids
                .filter { !used.contains($0.key) }
                .map { (index: $0.key, distance: hypot($0.value.x - blob.centroid.x, $0.value.y - blob.centroid.y)) }
                .filter { $0.distance < maxJump }
                .min { $0.distance < $1.distance }
            let index = match?.index ?? (1...UInt8(Self.maxPlayers)).first { !used.contains($0) && previousCentroids[$0] == nil }
                ?? (1...UInt8(Self.maxPlayers)).first { !used.contains($0) }!
            used.insert(index)
            centroids[index] = blob.centroid
            // a blob that was here last frame is one frame older; a new one starts at 1
            let age = (match == nil ? 0 : ages[index] ?? 0) + 1
            newAges[index] = age
            for i in blob.pixels { found[i] = index }
            if age >= persistFrames { for i in blob.pixels { shown[i] = index } }
        }
        previousCentroids = centroids
        ages = newAges
        return (shown, found)
    }
}
