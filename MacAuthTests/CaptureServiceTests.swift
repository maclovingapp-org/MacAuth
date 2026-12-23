import Foundation
import MacAuthCore
import ScreenCaptureKit
import Testing
@testable import MacAuth

/// Records picker lifecycle calls; never shows system UI.
@MainActor
final class FakePicker: ContentPicking {
    enum Behavior { case waitForever, failImmediately, failLater }

    var behavior: Behavior
    private(set) var beginCount = 0
    private(set) var endCount = 0
    private(set) var observer: PickerObserver?

    init(behavior: Behavior) { self.behavior = behavior }

    func begin(with observer: PickerObserver) {
        beginCount += 1
        self.observer = observer
        switch behavior {
        case .waitForever:
            break
        case .failImmediately:
            observer.contentSharingPickerStartDidFailWithError(CocoaError(.featureUnsupported))
        case .failLater:
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(20))
                observer.contentSharingPickerStartDidFailWithError(CocoaError(.featureUnsupported))
            }
        }
    }

    func end(with observer: PickerObserver) {
        endCount += 1
    }
}

@Suite("Screen capture lifecycle")
@MainActor
struct CaptureServiceTests {
    @Test("A single still is configured without audio or cursor, at native pixels")
    func configuration() {
        let configuration = ScreenCaptureService.makeConfiguration(
            contentRect: CGRect(x: 0, y: 0, width: 1_512, height: 982),
            pointPixelScale: 2
        )
        #expect(configuration.capturesAudio == false)
        #expect(configuration.showsCursor == false)
        #expect(configuration.width == 3_024)
        #expect(configuration.height == 1_964)
    }

    @Test("Picker failure tears down and reports unavailable", arguments: [FakePicker.Behavior.failImmediately, .failLater])
    func failureTearsDown(behavior: FakePicker.Behavior) async {
        let picker = FakePicker(behavior: behavior)
        let service = ScreenCaptureService(picker: picker)
        await #expect(throws: ScreenCaptureError.pickerUnavailable) {
            _ = try await service.captureQRPayloads()
        }
        #expect(picker.beginCount == 1)
        #expect(picker.endCount == 1)
        #expect(service.isCapturing == false)
        #expect(picker.observer?.isWaiting == false)
    }

    @Test("Task cancellation tears down the picker")
    func cancellationTearsDown() async {
        let picker = FakePicker(behavior: .waitForever)
        let service = ScreenCaptureService(picker: picker)
        let task = Task { @MainActor in
            try await service.captureQRPayloads()
        }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(service.isCapturing)
        task.cancel()
        let result = await task.result
        #expect(throws: ScreenCaptureError.cancelled) { try result.get() }
        #expect(picker.endCount == 1)
        #expect(service.isCapturing == false)
    }

    @Test("User cancel in the picker resolves once; later callbacks are ignored")
    func userCancel() async {
        let picker = FakePicker(behavior: .waitForever)
        let service = ScreenCaptureService(picker: picker)
        let task = Task { @MainActor in try await service.captureQRPayloads() }
        try? await Task.sleep(for: .milliseconds(50))
        picker.observer?.cancel()
        picker.observer?.cancel()
        picker.observer?.contentSharingPickerStartDidFailWithError(CocoaError(.featureUnsupported))
        let result = await task.result
        #expect(throws: ScreenCaptureError.cancelled) { try result.get() }
        #expect(picker.endCount == 1)
    }

    @Test("A second scan while one is running is refused")
    func busy() async {
        let picker = FakePicker(behavior: .waitForever)
        let service = ScreenCaptureService(picker: picker)
        let first = Task { @MainActor in try await service.captureQRPayloads() }
        try? await Task.sleep(for: .milliseconds(30))
        await #expect(throws: ScreenCaptureError.busy) { _ = try await service.captureQRPayloads() }
        first.cancel()
        _ = await first.result
    }

    @Test("Simulated capture runs the real detector without permission")
    func simulated() async throws {
        let capture = SimulatedScreenCapture(payload: UITestFixtures.scanPayload)
        #expect(try await capture.captureQRPayloads() == [UITestFixtures.scanPayload])
    }
}
