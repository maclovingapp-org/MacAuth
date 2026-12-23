import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Local QR detection with Vision, restricted to the QR symbology.
///
/// Runs synchronously on the calling (background) context. Strategy:
/// 1. One request over the whole image (downsampled only if enormous).
/// 2. If nothing is found, a bounded tiled retry: a 2×2 grid, then a 3×3 grid
///    for large frames, each tile overlapping its neighbours by 20%, so a
///    small QR code on a 4K/5K display is still found. At most 13 extra passes.
///
/// No image data leaves this function; only decoded payload strings return.
enum QRDetector {
    enum DetectionError: Error, Sendable {
        case visionFailed
    }

    /// Frames larger than this many pixels are downsampled before detection
    /// to cap memory. 60 MP comfortably covers a 6K display at native scale.
    static let maximumPixels = 60_000_000

    static func detectPayloads(
        in image: CGImage,
        orientation: CGImagePropertyOrientation = .up
    ) throws(DetectionError) -> [String] {
        let signpostID = Log.signposter.makeSignpostID()
        let state = Log.signposter.beginInterval("QRDetection", id: signpostID)
        defer { Log.signposter.endInterval("QRDetection", state) }

        let working = downsampledIfNeeded(image)

        var payloads = try detect(in: working, orientation: orientation)
        if !payloads.isEmpty { return unique(payloads) }

        let grids = max(working.width, working.height) >= 2_400 ? [2, 3] : [2]
        for grid in grids {
            for tile in tiles(width: working.width, height: working.height, grid: grid) {
                guard let cropped = autoreleasepool(invoking: { working.cropping(to: tile) }) else { continue }
                payloads += try detect(in: cropped, orientation: orientation)
            }
            if !payloads.isEmpty { break }
        }
        return unique(payloads)
    }

    private static func detect(in image: CGImage, orientation: CGImagePropertyOrientation) throws(DetectionError) -> [String] {
        // The pool releases Vision's intermediate buffers after each pass.
        let result: [String]? = autoreleasepool {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return nil
            }
            return (request.results ?? []).compactMap(\.payloadStringValue)
        }
        guard let result else { throw .visionFailed }
        return result
    }

    static func tiles(width: Int, height: Int, grid: Int) -> [CGRect] {
        let tileWidth = Double(width) / Double(grid)
        let tileHeight = Double(height) / Double(grid)
        let overlapX = tileWidth * 0.2
        let overlapY = tileHeight * 0.2
        var rects: [CGRect] = []
        for row in 0..<grid {
            for column in 0..<grid {
                let rect = CGRect(
                    x: Double(column) * tileWidth - overlapX,
                    y: Double(row) * tileHeight - overlapY,
                    width: tileWidth + 2 * overlapX,
                    height: tileHeight + 2 * overlapY
                ).intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
                rects.append(rect)
            }
        }
        return rects
    }

    private static func downsampledIfNeeded(_ image: CGImage) -> CGImage {
        let pixels = image.width * image.height
        guard pixels > maximumPixels else { return image }
        let scale = (Double(maximumPixels) / Double(pixels)).squareRoot()
        let width = Int(Double(image.width) * scale)
        let height = Int(Double(image.height) * scale)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private static func unique(_ payloads: [String]) -> [String] {
        var seen: Set<String> = []
        return payloads.filter { seen.insert($0).inserted }
    }
}
