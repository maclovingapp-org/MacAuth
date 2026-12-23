import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ScreenCaptureKit
import Synchronization

enum ScreenCaptureError: Error, Equatable, Sendable {
    case cancelled
    case permissionDenied
    case pickerUnavailable
    case busy
    case captureFailed
    case detectionFailed
}

/// Produces QR payload strings from exactly one still frame of content the
/// user picks. Implementations never persist the frame.
@MainActor
protocol ScreenCapturing: AnyObject {
    func captureQRPayloads() async throws(ScreenCaptureError) -> [String]
}

/// Picked content, boxed so it can cross from the picker callback (arbitrary
/// thread) to the capture task. `SCContentFilter` is an immutable description
/// of what to capture; it is created by the system and never mutated here.
struct PickedContent: @unchecked Sendable {
    let filter: SCContentFilter
}

/// Receives system picker callbacks and resumes exactly one continuation.
final class PickerObserver: NSObject, SCContentSharingPickerObserver, Sendable {
    private let pending = Mutex<CheckedContinuation<PickedContent, any Error>?>(nil)

    func install(_ continuation: CheckedContinuation<PickedContent, any Error>) {
        let previous = pending.withLock { current in
            let old = current
            current = continuation
            return old
        }
        previous?.resume(throwing: ScreenCaptureError.cancelled)
    }

    /// Resolves with cancellation; safe to call repeatedly.
    func cancel() {
        take()?.resume(throwing: ScreenCaptureError.cancelled)
    }

    var isWaiting: Bool { pending.withLock { $0 != nil } }

    private func take() -> CheckedContinuation<PickedContent, any Error>? {
        pending.withLock { current in
            let continuation = current
            current = nil
            return continuation
        }
    }

    // MARK: SCContentSharingPickerObserver

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        take()?.resume(throwing: ScreenCaptureError.cancelled)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        take()?.resume(returning: PickedContent(filter: filter))
    }

    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        take()?.resume(throwing: ScreenCaptureError.pickerUnavailable)
    }
}

/// Seam over the shared system picker so teardown can be tested.
@MainActor
protocol ContentPicking: AnyObject {
    func begin(with observer: PickerObserver)
    func end(with observer: PickerObserver)
}

/// Drives `SCContentSharingPicker.shared`: single window or single display,
/// MacAuth itself excluded, no changing the selection after picking.
@MainActor
final class SystemContentPicker: ContentPicking {
    func begin(with observer: PickerObserver) {
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow, .singleDisplay]
        configuration.excludedBundleIDs = [AppInfo.bundleIdentifier]
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.add(observer)
        picker.isActive = true
        picker.present()
    }

    func end(with observer: PickerObserver) {
        let picker = SCContentSharingPicker.shared
        picker.remove(observer)
        picker.isActive = false
    }
}

/// One-shot screen scan:
/// 1. present the system content-sharing picker;
/// 2. capture exactly one still at native resolution with `SCScreenshotManager`
///    (no `SCStream` is created, no audio is configured);
/// 3. tear down the picker on every path (success, cancel, error, task cancel);
/// 4. detect QR codes in memory and let the frame go out of scope.
@MainActor
final class ScreenCaptureService: ScreenCapturing {
    private let picker: any ContentPicking
    private(set) var isCapturing = false

    init(picker: any ContentPicking = SystemContentPicker()) {
        self.picker = picker
    }

    func captureQRPayloads() async throws(ScreenCaptureError) -> [String] {
        guard !isCapturing else { throw .busy }
        isCapturing = true
        defer { isCapturing = false }

        let content = try await pickContent()

        // A display capture would include MacAuth's own windows, so step aside
        // briefly; window captures don't need this.
        let isDisplay = content.filter.style == .display
        if isDisplay {
            NSApp.hide(nil)
            try? await Task.sleep(for: .milliseconds(350))
        }
        defer {
            if isDisplay {
                NSApp.unhide(nil)
                NSApp.activate()
            }
        }
        guard !Task.isCancelled else { throw .cancelled }
        return try await Self.captureAndDetect(content)
    }

    func pickContent() async throws(ScreenCaptureError) -> PickedContent {
        let observer = PickerObserver()
        let picker = picker
        defer {
            // Runs on every exit path: success, cancel, error, task cancellation.
            observer.cancel()
            picker.end(with: observer)
        }
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    // Install before presenting so even a synchronous picker
                    // failure resumes the continuation.
                    observer.install(continuation)
                    picker.begin(with: observer)
                    if Task.isCancelled { observer.cancel() }
                }
            } onCancel: {
                observer.cancel()
            }
        } catch let error as ScreenCaptureError {
            throw error
        } catch {
            throw .pickerUnavailable
        }
    }

    /// Stream configuration for a single still: native pixel size, no cursor,
    /// and audio explicitly off.
    nonisolated static func makeConfiguration(contentRect: CGRect, pointPixelScale: Double) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((contentRect.width * pointPixelScale).rounded()))
        configuration.height = max(1, Int((contentRect.height * pointPixelScale).rounded()))
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        return configuration
    }

    nonisolated private static func captureAndDetect(_ content: PickedContent) async throws(ScreenCaptureError) -> [String] {
        let signpostID = Log.signposter.makeSignpostID()
        let state = Log.signposter.beginInterval("ScreenStill", id: signpostID)
        let filter = content.filter
        let configuration = makeConfiguration(
            contentRect: filter.contentRect,
            pointPixelScale: Double(filter.pointPixelScale)
        )
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            Log.signposter.endInterval("ScreenStill", state)
            if let streamError = error as? SCStreamError, streamError.code == .userDeclined {
                throw .permissionDenied
            }
            Log.capture.error("Still capture failed: \((error as NSError).code, privacy: .public)")
            throw .captureFailed
        }
        Log.signposter.endInterval("ScreenStill", state)

        // The frame lives only in this scope; it is released on return.
        do {
            return try QRDetector.detectPayloads(in: image)
        } catch {
            throw .detectionFailed
        }
    }
}

/// UI-test double: renders a synthetic QR code in memory and runs the real
/// detector on it, without touching screen-capture permission.
@MainActor
final class SimulatedScreenCapture: ScreenCapturing {
    var payload: String
    var outcome: ScreenCaptureError?

    init(payload: String, outcome: ScreenCaptureError? = nil) {
        self.payload = payload
        self.outcome = outcome
    }

    func captureQRPayloads() async throws(ScreenCaptureError) -> [String] {
        if let outcome { throw outcome }
        guard let image = QRFixtureRenderer.render(payload, canvas: CGSize(width: 1_600, height: 1_000)) else {
            throw .captureFailed
        }
        do {
            return try QRDetector.detectPayloads(in: image)
        } catch {
            throw .detectionFailed
        }
    }
}

/// Renders QR codes with Core Image for tests and simulated capture.
enum QRFixtureRenderer {
    static func render(_ payload: String, canvas: CGSize, dark: Bool = false, codeFraction: Double = 0.3) -> CGImage? {
        let filter = CIFilter(name: "CIQRCodeGenerator")
        filter?.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter?.setValue("M", forKey: "inputCorrectionLevel")
        guard let code = filter?.outputImage else { return nil }
        let side = min(canvas.width, canvas.height) * codeFraction
        let scale = side / code.extent.width
        let scaled = code.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let codeImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }

        guard let bitmap = CGContext(
            data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        bitmap.setFillColor(dark ? CGColor(gray: 0.12, alpha: 1) : CGColor(gray: 0.96, alpha: 1))
        bitmap.fill(CGRect(origin: .zero, size: canvas))
        // A white quiet zone keeps the code readable on dark surroundings.
        let quiet = side * 0.12
        let origin = CGPoint(x: (canvas.width - side) / 2, y: (canvas.height - side) / 2)
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: origin.x - quiet, y: origin.y - quiet, width: side + 2 * quiet, height: side + 2 * quiet))
        bitmap.interpolationQuality = .none
        bitmap.draw(codeImage, in: CGRect(origin: origin, size: CGSize(width: side, height: side)))
        return bitmap.makeImage()
    }
}
