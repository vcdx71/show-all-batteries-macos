import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Caches color-graded Apple AirPods Max colorway renders (Lightning A2096 & USB-C A3184)
/// and cool-slate inactive grayscale images using native CoreGraphics + ImageIO.
public final class DeviceArtworkCache: @unchecked Sendable {
    public struct ColorGrade: Sendable, Equatable {
        public let shadow: (Double, Double, Double)
        public let midtone: (Double, Double, Double)
        public let highlight: (Double, Double, Double)
        public let gamma: Double

        public init(
            shadow: (Double, Double, Double),
            midtone: (Double, Double, Double),
            highlight: (Double, Double, Double),
            gamma: Double
        ) {
            self.shadow = shadow
            self.midtone = midtone
            self.highlight = highlight
            self.gamma = gamma
        }

        public static func == (lhs: ColorGrade, rhs: ColorGrade) -> Bool {
            lhs.shadow == rhs.shadow
                && lhs.midtone == rhs.midtone
                && lhs.highlight == rhs.highlight
                && lhs.gamma == rhs.gamma
        }
    }

    public static let airPodsMaxGrades: [String: ColorGrade] = [
        // Lightning (A2096)
        "space_gray": ColorGrade(shadow: (22, 24, 28), midtone: (62, 66, 73), highlight: (126, 131, 140), gamma: 1.18),
        "sky_blue": ColorGrade(shadow: (58, 86, 112), midtone: (138, 174, 204), highlight: (218, 232, 244), gamma: 1.0),
        "pink": ColorGrade(shadow: (132, 62, 64), midtone: (222, 134, 134), highlight: (247, 214, 212), gamma: 0.98),
        "green": ColorGrade(shadow: (68, 92, 74), midtone: (154, 182, 158), highlight: (222, 234, 222), gamma: 1.0),
        // USB-C (A3184)
        "midnight": ColorGrade(shadow: (18, 24, 36), midtone: (44, 54, 72), highlight: (104, 118, 138), gamma: 1.24),
        "starlight": ColorGrade(shadow: (112, 102, 88), midtone: (206, 196, 178), highlight: (246, 242, 232), gamma: 0.96),
        "blue": ColorGrade(shadow: (46, 68, 96), midtone: (118, 148, 180), highlight: (202, 218, 234), gamma: 1.04),
        "orange": ColorGrade(shadow: (146, 76, 52), midtone: (232, 154, 120), highlight: (250, 222, 204), gamma: 0.98),
        "purple": ColorGrade(shadow: (86, 74, 112), midtone: (168, 154, 194), highlight: (228, 222, 240), gamma: 1.0)
    ]

    public static let defaultMaxDisplayPixelSize = 512
    public static let shared = DeviceArtworkCache()

    private let lock = NSLock()
    private let cacheDirectory: URL
    private var pathCache: [String: URL] = [:]
    private var imageCache: [String: NSImage] = [:]

    public init(cacheDirectory: URL? = nil) {
        self.cacheDirectory = cacheDirectory ?? AppPaths.iconCacheDirectory
    }

    /// Generates (or returns cached) color-graded AirPods Max PNG URL.
    /// Returns `nil` for `"silver"` so the bundled studio Silver PNG is used directly.
    public func ensureAirPodsMaxColorPNG(colorway: String, isCharging: Bool) -> URL? {
        let normalized = colorway.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty || normalized == "silver" {
            return nil
        }
        guard let grade = Self.airPodsMaxGrades[normalized] else {
            return nil
        }

        let variant = isCharging ? "charging" : "top"
        let cacheKey = "\(normalized)_\(variant)"

        lock.lock()
        if let existing = pathCache[cacheKey], FileManager.default.fileExists(atPath: existing.path) {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let targetURL = cacheDirectory.appendingPathComponent("airpods_max_\(normalized)_\(variant)_v2.png")
        if FileManager.default.fileExists(atPath: targetURL.path) {
            lock.lock()
            pathCache[cacheKey] = targetURL
            lock.unlock()
            return targetURL
        }

        let sourceFilename = isCharging ? "airpods_max_charging.png" : "airpods_max.png"
        guard let sourceURL = AppResources.deviceImageURL(filename: sourceFilename),
              let sourceImage = loadCGImage(from: sourceURL),
              let graded = Self.applyAnodizedColorGrade(to: sourceImage, grade: grade) else {
            return nil
        }

        if writePNG(graded, to: targetURL) {
            lock.lock()
            pathCache[cacheKey] = targetURL
            lock.unlock()
            return targetURL
        }
        return nil
    }

    /// Loads and caches an `NSImage` for the given file URL, optionally downscaling oversized artwork
    /// (such as high-resolution Logi Options+ WebP renders) and/or converting to cool-slate grayscale.
    public func loadImage(
        from url: URL,
        inactiveGrayscale: Bool = false,
        maxPixelSize: Int? = defaultMaxDisplayPixelSize
    ) -> NSImage? {
        let effectiveMax = maxPixelSize.flatMap { $0 > 0 ? $0 : nil }
        let key = "\(url.path)|gray=\(inactiveGrayscale)|max=\(effectiveMax ?? 0)"
        lock.lock()
        if let cached = imageCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let cg = loadCGImage(from: url, maxPixelSize: effectiveMax) else { return nil }
        let finalCG = inactiveGrayscale ? (Self.applyCoolSlateGrayscale(to: cg) ?? cg) : cg
        let image = NSImage(cgImage: finalCG, size: NSSize(width: finalCG.width, height: finalCG.height))

        lock.lock()
        imageCache[key] = image
        lock.unlock()
        return image
    }

    /// Exact upstream anodized 3-point tonal ramp grading algorithm on transparent studio Silver renders.
    public static func applyAnodizedColorGrade(to source: CGImage, grade: ColorGrade) -> CGImage? {
        let width = source.width
        let height = source.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        let count = width * height
        for i in 0..<count {
            let offset = i * 4
            let a = buffer[offset + 3]
            if a == 0 { continue }

            let alphaF = Double(a) / 255.0
            let r = min(255.0, Double(buffer[offset]) / alphaF)
            let g = min(255.0, Double(buffer[offset + 1]) / alphaF)
            let b = min(255.0, Double(buffer[offset + 2]) / alphaF)

            let lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0

            var outR: Double
            var outG: Double
            var outB: Double

            if lum < 0.08 {
                let scale = max(0.0, lum / 0.08)
                outR = grade.shadow.0 * scale
                outG = grade.shadow.1 * scale
                outB = grade.shadow.2 * scale
            } else {
                let clampedLum = min(max(lum, 0.0), 1.0)
                let t = pow(clampedLum, grade.gamma)
                if t < 0.55 {
                    let k = t / 0.55
                    outR = lerp(grade.shadow.0, grade.midtone.0, k)
                    outG = lerp(grade.shadow.1, grade.midtone.1, k)
                    outB = lerp(grade.shadow.2, grade.midtone.2, k)
                } else {
                    let k = (t - 0.55) / 0.45
                    outR = lerp(grade.midtone.0, grade.highlight.0, k)
                    outG = lerp(grade.midtone.1, grade.highlight.1, k)
                    outB = lerp(grade.midtone.2, grade.highlight.2, k)
                }

                if lum > 0.92 {
                    let spec = ((lum - 0.92) / 0.08) * 0.24
                    outR = lerp(outR, 245.0, spec)
                    outG = lerp(outG, 247.0, spec)
                    outB = lerp(outB, 250.0, spec)
                }
            }

            // Re-premultiply cleanly for CGImage export
            buffer[offset] = clampByte(outR * alphaF)
            buffer[offset + 1] = clampByte(outG * alphaF)
            buffer[offset + 2] = clampByte(outB * alphaF)
        }

        return ctx.makeImage()
    }

    /// Upstream inactive card cool-slate grayscale: `gray = clamp(lum * 0.85 + 24), B = min(255, gray + 5)`.
    public static func applyCoolSlateGrayscale(to source: CGImage) -> CGImage? {
        let width = source.width
        let height = source.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        let count = width * height
        for i in 0..<count {
            let offset = i * 4
            let a = buffer[offset + 3]
            if a == 0 { continue }

            let alphaF = Double(a) / 255.0
            let r = min(255.0, Double(buffer[offset]) / alphaF)
            let g = min(255.0, Double(buffer[offset + 1]) / alphaF)
            let b = min(255.0, Double(buffer[offset + 2]) / alphaF)
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            let gray = min(max(lum * 0.85 + 24.0, 0.0), 255.0)
            let blue = min(255.0, gray + 5.0)

            buffer[offset] = clampByte(gray * alphaF)
            buffer[offset + 1] = clampByte(gray * alphaF)
            buffer[offset + 2] = clampByte(blue * alphaF)
        }

        return ctx.makeImage()
    }

    private func loadCGImage(from url: URL, maxPixelSize: Int? = nil) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        if let maxPx = maxPixelSize,
           maxPx > 0,
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           max(w, h) > maxPx {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPx
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return thumb
            }
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private func writePNG(_ image: CGImage, to url: URL) -> Bool {
        AppPaths.ensureDirectoryExists(url.deletingLastPathComponent())
        let tmp = url.appendingPathExtension("tmp.\(UUID().uuidString.prefix(8))")
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * min(max(t, 0.0), 1.0)
    }

    private static func clampByte(_ value: Double) -> UInt8 {
        UInt8(min(max(Int(value.rounded()), 0), 255))
    }
}
