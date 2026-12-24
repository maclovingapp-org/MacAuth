import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Loads user-chosen images for local QR detection. Supports PNG, JPEG, HEIC,
/// TIFF (via ImageIO) and PDF (first pages rendered at 2×). Nothing is cached
/// or written to disk, and no security-scoped bookmark is kept.
enum ImageLoader {
    enum LoadError: Error, Sendable {
        case unreadable
        case unsupportedType
        case tooLarge
    }

    static let supportedTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .pdf, .image]
    static let maximumFileBytes = 80 * 1_024 * 1_024
    static let maximumPDFPages = 3
    /// Larger than any real photo or screenshot; more is refused undecoded.
    static let maximumDeclaredPixels = 1_000_000_000.0
    /// Most files read in one import, so a huge folder can't stall MacAuth.
    static let maximumFilesPerImport = 100

    /// Turns chosen files and folders into the image and PDF files to read.
    /// Folders contribute the supported files directly inside them (not
    /// subfolders), in name order. Unsupported files are left out.
    static func expand(_ urls: [URL]) -> [URL] {
        var files: [URL] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let contents = (try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.contentTypeKey, .isRegularFileKey], options: [.skipsHiddenFiles]
                )) ?? []
                files += contents
                    .filter { isSupported($0) }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else if isSupported(url) {
                files.append(url)
            }
        }
        return Array(files.prefix(maximumFilesPerImport))
    }

    static func isSupported(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey])
        guard values?.isRegularFile != false else { return false }
        let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension)
        guard let type else { return false }
        return supportedTypes.contains { type.conforms(to: $0) }
    }

    struct LoadedImage: @unchecked Sendable {
        // CGImage is immutable; the wrapper only moves it to the detection task.
        let image: CGImage
        let orientation: CGImagePropertyOrientation
    }

    /// Reads the file and returns every QR payload found. Runs off the main actor.
    static func detectPayloads(in url: URL) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) {
            let images = try load(url)
            var payloads: [String] = []
            for loaded in images {
                payloads += try QRDetector.detectPayloads(in: loaded.image, orientation: loaded.orientation)
            }
            return payloads
        }.value
    }

    @MainActor
    static func detectPayloads(in image: NSImage) async throws -> [String] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw LoadError.unreadable
        }
        let loaded = LoadedImage(image: cgImage, orientation: .up)
        return try await Task.detached(priority: .userInitiated) {
            try QRDetector.detectPayloads(in: loaded.image, orientation: loaded.orientation)
        }.value
    }

    static func load(_ url: URL) throws -> [LoadedImage] {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        if let size = values?.fileSize, size > maximumFileBytes { throw LoadError.tooLarge }
        if let type = values?.contentType, type.conforms(to: .pdf) {
            return try renderPDF(url)
        }

        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(source) > 0 else {
            throw LoadError.unreadable
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any]
        guard let image = try makeImage(from: source, properties: properties, options: options) else {
            throw LoadError.unreadable
        }
        var orientation = CGImagePropertyOrientation.up
        if let properties,
           let raw = properties[kCGImagePropertyOrientation] as? UInt32,
           let parsed = CGImagePropertyOrientation(rawValue: raw) {
            orientation = parsed
        }
        return [LoadedImage(image: image, orientation: orientation)]
    }

    /// Decodes at full size, or reduced to `QRDetector.maximumPixels`: a small
    /// file can declare dimensions that would need gigabytes to decode.
    private static func makeImage(
        from source: CGImageSource, properties: [CFString: Any]?, options: CFDictionary
    ) throws -> CGImage? {
        let width = (properties?[kCGImagePropertyPixelWidth] as? Double) ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? Double) ?? 0
        let pixels = width * height
        guard pixels <= maximumDeclaredPixels else { throw LoadError.tooLarge }
        guard pixels > Double(QRDetector.maximumPixels) else {
            return CGImageSourceCreateImageAtIndex(source, 0, options)
        }
        let scale = (Double(QRDetector.maximumPixels) / pixels).squareRoot()
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(width, height) * scale),
            kCGImageSourceShouldCache: false,
        ] as CFDictionary)
    }

    private static func renderPDF(_ url: URL) throws -> [LoadedImage] {
        guard let document = CGPDFDocument(url as CFURL), document.numberOfPages > 0 else {
            throw LoadError.unreadable
        }
        var images: [LoadedImage] = []
        for pageNumber in 1...min(document.numberOfPages, maximumPDFPages) {
            guard let page = document.page(at: pageNumber) else { continue }
            let box = page.getBoxRect(.mediaBox)
            let scale = 2.0
            // Compared as Double: a crafted page size may not fit in Int.
            let pageWidth = box.width * scale
            let pageHeight = box.height * scale
            guard pageWidth >= 1, pageHeight >= 1,
                  pageWidth * pageHeight <= Double(QRDetector.maximumPixels) else { continue }
            let width = Int(pageWidth)
            let height = Int(pageHeight)
            guard let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { continue }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.origin.x, y: -box.origin.y)
            context.drawPDFPage(page)
            if let image = context.makeImage() {
                images.append(LoadedImage(image: image, orientation: .up))
            }
        }
        guard !images.isEmpty else { throw LoadError.unreadable }
        return images
    }
}
