import AppKit

/// A direct Gaussian blur of the thumbnail in linear light. The mask stays sharp.
/// Builds one small texture on artwork change, without per-frame filtering.
enum BlurredArtwork {
    private static let side = 40

    static func make(from image: NSImage) -> NSImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let source = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: side * 4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = source.data else { return nil }
        let graphics = NSGraphicsContext(cgContext: source, flipped: false)
        graphics.imageInterpolation = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()

        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        func encoded(_ c: Double) -> UInt8 {
            let srgb = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1.0 / 2.4) - 0.055
            return UInt8(clamping: Int((srgb * 255).rounded()))
        }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var pixels = [SIMD4<Double>](repeating: .zero, count: side * side)
        for i in pixels.indices {
            let a = Double(bytes[i*4+3])
            guard a > 0 else { continue }
            pixels[i] = SIMD4(linear(Double(bytes[i*4])/a), linear(Double(bytes[i*4+1])/a),
                              linear(Double(bytes[i*4+2])/a), 1) * (a / 255)
        }

        // Each pass also transposes. Dividing by accumulated alpha after both passes
        // normalizes the kernel at edges and excludes the transparent rounded corners.
        func pass(_ input: [SIMD4<Double>], sigma: Double) -> [SIMD4<Double>] {
            let weights: [Double] = (0..<side).map { offset in
                let d = Double(offset) / sigma
                return exp(-0.5 * d * d)
            }
            var result = [SIMD4<Double>](repeating: .zero, count: input.count)
            for y in 0..<side {
                for x in 0..<side {
                    var sum = SIMD4<Double>.zero
                    for k in 0..<side { sum += input[y * side + k] * weights[abs(x - k)] }
                    result[x * side + y] = sum
                }
            }
            return result
        }
        let field = pass(pass(pixels, sigma: 4.5), sigma: 7.2)
        guard field[0].w > 0 else { return nil }
        for (i,p) in field.enumerated() {
            bytes[i*4] = encoded(p.x / p.w)
            bytes[i*4+1] = encoded(p.y / p.w)
            bytes[i*4+2] = encoded(p.z / p.w)
            bytes[i*4+3] = 255
        }
        // Estimate visibility from the five bar centers in the lower 75% of
        // the texture. A strong single channel keeps deep blues and reds intact.
        // The estimate is independent of instantaneous audio levels.
        let count = side * side
        let bars = 5
        let firstRow = side / 4
        var mean = 0.0
        for bar in 0..<bars {
            let x = (2 * bar + 1) * side / (2 * bars)
            for y in firstRow..<side {
                let offset = (y * side + x) * 4
                mean += Double(max(bytes[offset], bytes[offset+1], bytes[offset+2]))
            }
        }
        mean /= Double(bars * (side - firstRow) * 255)
        let u = min(1, max(0, (0.26 - mean) / 0.21))
        let lift = 0.46 * u * u * (3 - 2 * u)
        if lift > 0 {
            for i in 0..<count {
                let j = 4 * i
                let rgb = SIMD3(Double(bytes[j]), Double(bytes[j+1]), Double(bytes[j+2])) / 255.0
                let peak = max(rgb.x, rgb.y, rgb.z)
                // Compress highlights. Avoid amplifying chroma noise close to black.
                let amount = lift * (1 - peak) * (0.66 + 0.34 * peak / (peak + mean + 0.01))
                let color = rgb + amount * (rgb + 0.028) / (peak + 0.028)
                for k in 0..<3 {
                    bytes[j+k] = UInt8(clamping: Int((color[k] * 255).rounded()))
                }
            }
        }
        guard let cg = source.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }
}
