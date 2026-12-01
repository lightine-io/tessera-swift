import AVFoundation
import Testing
@testable import Tessera

/// The scanners here are built and closed, never started: no camera is opened.
@Suite(.serialized) struct CameraScannerConveniencesTests {
    @Test func noArgumentsBuildsAScanner() {
        let scanner = AVCaptureMrzScanner()
        scanner.close()
    }

    @Test func positionOnlyBuildsAScanner() {
        let scanner = AVCaptureMrzScanner(position: .front)
        scanner.close()
    }

    @Test func modeOnlyBuildsAScanner() {
        let scanner = AVCaptureMrzScanner(mode: .lenient)
        scanner.close()
    }

    @Test func positionAndModeBuildAScanner() {
        let scanner = AVCaptureMrzScanner(position: .back, mode: .lenient)
        scanner.close()
    }

    @Test func positionsMapToTheKotlinNumbers() {
        #expect(AVCaptureMrzScanner.usualParts(position: .back, mode: .strict).cameraPosition == 1)
        #expect(AVCaptureMrzScanner.usualParts(position: .front, mode: .strict).cameraPosition == 2)
    }

    @Test func theModeIsPassedOn() {
        #expect(AVCaptureMrzScanner.usualParts(position: .back, mode: .strict).mode === ParsingMode.strict)
        #expect(AVCaptureMrzScanner.usualParts(position: .back, mode: .lenient).mode === ParsingMode.lenient)
    }

    @Test func theRecognizerIsTheSdksOwnAndNewEachTime() {
        let first = AVCaptureMrzScanner.usualParts(position: .back, mode: .strict).recognizer
        let second = AVCaptureMrzScanner.usualParts(position: .back, mode: .strict).recognizer
        #expect(first is VisionMrzTextRecognizer)
        #expect(first !== second, "a scanner closes its recognizer, so two scanners must not share one")
    }

    @Test func theSinkIsTheRegisteredOne() {
        let sink = RecordingSink()
        TelemetrySinkRegistry.shared.register(sink: sink)
        defer { TelemetrySinkRegistry.shared.reset() }
        #expect(AVCaptureMrzScanner.usualParts(position: .back, mode: .strict).telemetry === sink)
    }
}

private final class RecordingSink: NSObject, TelemetrySink {
    func record(event: TelemetryEvent) {}
}
