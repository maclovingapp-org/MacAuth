import CoreGraphics
import ImageIO
import MacAuthCore
import Testing
@testable import MacAuth

/// QR detection against sanitized, generated fixtures. The payloads use the
/// public RFC 6238 sample key or obviously synthetic keys.
@Suite("QR detection (Vision)")
struct QRDetectionTests {
    static let payload = "otpauth://totp/Fixture:qa@example.test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Fixture"
    static let secondPayload = "otpauth://totp/Other:qa2@example.test?secret=JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP&issuer=Other"

    @Test("Detects a code at 1× and 2× scale", arguments: [CGSize(width: 1_440, height: 900), CGSize(width: 2_880, height: 1_800)])
    func scales(canvas: CGSize) throws {
        let image = try #require(QRFixtureRenderer.render(Self.payload, canvas: canvas))
        #expect(try QRDetector.detectPayloads(in: image) == [Self.payload])
    }

    @Test("Detects on dark and light surroundings", arguments: [false, true])
    func surroundings(dark: Bool) throws {
        let image = try #require(QRFixtureRenderer.render(Self.payload, canvas: CGSize(width: 1_200, height: 800), dark: dark))
        #expect(try QRDetector.detectPayloads(in: image) == [Self.payload])
    }

    @Test("Honours image orientation", arguments: [CGImagePropertyOrientation.right, .down, .left])
    func orientation(_ orientation: CGImagePropertyOrientation) throws {
        let upright = try #require(QRFixtureRenderer.render(Self.payload, canvas: CGSize(width: 900, height: 900)))
        let rotated = try #require(rotate(upright, for: orientation))
        #expect(try QRDetector.detectPayloads(in: rotated, orientation: orientation) == [Self.payload])
    }

    @Test("Finds a small code on a 4K frame via bounded tiling")
    func fourK() throws {
        let image = try #require(QRFixtureRenderer.render(Self.payload, canvas: CGSize(width: 3_840, height: 2_160), codeFraction: 0.09))
        let clock = ContinuousClock()
        var payloads: [String] = []
        let elapsed = try clock.measure { payloads = try QRDetector.detectPayloads(in: image) }
        #expect(payloads == [Self.payload])
        // Budget from the product brief: roughly one second for a 4K frame.
        #expect(elapsed < .seconds(3), "4K detection took \(elapsed)")
    }

    @Test("Multiple codes produce multiple candidates")
    func multiple() throws {
        let image = try #require(renderTwoCodes())
        let payloads = try QRDetector.detectPayloads(in: image)
        #expect(Set(payloads) == [Self.payload, Self.secondPayload])
        let interpretation = QRPayloadInterpreter.interpret(payloads)
        #expect(interpretation.drafts.count == 2)
    }

    @Test("Non-QR images yield nothing")
    func noCode() throws {
        let context = try #require(CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 100, y: 100, width: 300, height: 40))
        let image = try #require(context.makeImage())
        #expect(try QRDetector.detectPayloads(in: image).isEmpty)
    }

    @Test("Malformed and unrelated payloads are recognised but not accepted")
    func malformed() throws {
        for payload in ["otpauth://totp/x?secret=NOT*BASE32", "https://example.test/menu"] {
            let image = try #require(QRFixtureRenderer.render(payload, canvas: CGSize(width: 800, height: 800)))
            let payloads = try QRDetector.detectPayloads(in: image)
            #expect(payloads == [payload])
            #expect(QRPayloadInterpreter.interpret(payloads).isEmpty)
        }
    }

    @Test("Tiles cover the whole frame with overlap")
    func tiles() {
        let tiles = QRDetector.tiles(width: 3_840, height: 2_160, grid: 3)
        #expect(tiles.count == 9)
        let union = tiles.reduce(CGRect.null) { $0.union($1) }
        #expect(union == CGRect(x: 0, y: 0, width: 3_840, height: 2_160))
    }

    // MARK: Helpers

    private func renderTwoCodes() -> CGImage? {
        guard let left = QRFixtureRenderer.render(Self.payload, canvas: CGSize(width: 800, height: 800), codeFraction: 0.5),
              let right = QRFixtureRenderer.render(Self.secondPayload, canvas: CGSize(width: 800, height: 800), codeFraction: 0.5),
              let context = CGContext(data: nil, width: 1_600, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(left, in: CGRect(x: 0, y: 0, width: 800, height: 800))
        context.draw(right, in: CGRect(x: 800, y: 0, width: 800, height: 800))
        return context.makeImage()
    }

    /// Produces pixel data that, when displayed with `orientation`, looks upright.
    private func rotate(_ image: CGImage, for orientation: CGImagePropertyOrientation) -> CGImage? {
        let width = image.width, height = image.height
        let swaps = orientation == .left || orientation == .right
        guard let context = CGContext(data: nil, width: swaps ? height : width, height: swaps ? width : height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let outWidth = Double(context.width), outHeight = Double(context.height)
        switch orientation {
        case .down:
            context.translateBy(x: outWidth, y: outHeight)
            context.rotate(by: .pi)
        case .right:
            context.translateBy(x: outWidth, y: 0)
            context.rotate(by: .pi / 2)
        case .left:
            context.translateBy(x: 0, y: outHeight)
            context.rotate(by: -.pi / 2)
        default:
            break
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
