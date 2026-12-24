import CoreGraphics
import Foundation
import ImageIO
import MacAuthCore
import Testing
import UniformTypeIdentifiers
@testable import MacAuth

/// Files a person might be sent: odd page sizes, huge images, and damaged data.
@Suite("Importing image files")
struct ImageLoaderTests {
    private func withFile(_ name: String, _ data: Data, _ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MacAuthTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: name)
        try data.write(to: url)
        try body(url)
    }

    private func pdf(mediaBox: String) -> Data {
        Data("""
        %PDF-1.4
        1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
        2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
        3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[\(mediaBox)]>>endobj
        trailer<</Root 1 0 R/Size 4>>
        %%EOF
        """.utf8)
    }

    @Test("A PDF with an absurd page size is refused, not a crash", arguments: [
        "0 0 99999999999999999999999999 99999999999999999999999999",
        "0 0 9000000000000000000 9000000000000000000",
        "0 0 4000000000 4000000000",
        "0 0 0 0",
        "0 0 0.1 0.1",
    ])
    func absurdPDFPages(mediaBox: String) throws {
        try withFile("page.pdf", pdf(mediaBox: mediaBox)) { url in
            #expect(throws: (any Error).self) { try ImageLoader.load(url) }
        }
    }

    @Test("An ordinary PDF page still renders at 2×")
    func ordinaryPDF() throws {
        try withFile("page.pdf", pdf(mediaBox: "0 0 612 792")) { url in
            let image = try #require(try ImageLoader.load(url).first?.image)
            #expect(image.width == 1_224)
            #expect(image.height == 1_584)
        }
    }

    @Test("A very large image is reduced while loading and its code is still found")
    func largeImage() throws {
        let canvas = CGSize(width: 12_000, height: 8_000)
        let image = try #require(QRFixtureRenderer.render(QRDetectionTests.payload, canvas: canvas))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        try withFile("large.png", data as Data) { url in
            let loaded = try #require(try ImageLoader.load(url).first)
            #expect(loaded.image.width * loaded.image.height <= QRDetector.maximumPixels)
            #expect(try QRDetector.detectPayloads(in: loaded.image) == [QRDetectionTests.payload])
        }
    }

    @Test("Damaged and random files never crash the loader")
    func damagedFiles() throws {
        let image = try #require(QRFixtureRenderer.render(QRDetectionTests.payload, canvas: CGSize(width: 400, height: 400)))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let valid = [UInt8](data as Data)
        var generator = SystemRandomNumberGenerator()
        for round in 0..<60 {
            var bytes = Array(valid.prefix(Int.random(in: 0...valid.count, using: &generator)))
            for _ in 0..<(round % 8) where !bytes.isEmpty {
                bytes[Int.random(in: 0..<bytes.count, using: &generator)] = .random(in: 0...255, using: &generator)
            }
            try withFile("damaged.png", Data(bytes)) { url in
                if let loaded = try? ImageLoader.load(url) {
                    for item in loaded { _ = try? QRDetector.detectPayloads(in: item.image) }
                }
            }
        }
    }
}
