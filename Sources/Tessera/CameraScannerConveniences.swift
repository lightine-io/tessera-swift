import AVFoundation
import TesseraCore

extension AVCaptureMrzScanner {
    /// A camera scanner with the usual choices made: the SDK's own text recognizer and the sink you
    /// registered with `TelemetrySinkRegistry.shared.register(sink:)` (none registered means no events
    /// are sent).
    ///
    /// ```swift
    /// let scanner = AVCaptureMrzScanner(mode: .lenient)
    /// ```
    ///
    /// **Choose the mode.** The default, `.strict`, needs each line read at its exact width. The
    /// text recognizer on a live camera often adds a stray space, so a live camera usually wants
    /// `.lenient`, which drops whitespace before matching. The samples and the ready-made scanner
    /// screen use `.lenient`.
    ///
    /// The sink is read once, when the scanner is created: register it first, and a sink registered
    /// later does not reach a scanner that already exists.
    ///
    /// The full ``init(recognizer:mode:telemetry:cameraPosition:)`` stays, for your own recognizer or
    /// sink.
    ///
    /// - Parameters:
    ///   - position: Which camera to use. The default is the back camera.
    ///   - mode: How tolerant the search for MRZ lines is of formatting noise. The default is `.strict`.
    public convenience init(position: AVCaptureDevice.Position = .back, mode: ParsingMode = .strict) {
        let parts = Self.usualParts(position: position, mode: mode)
        self.init(
            recognizer: parts.recognizer,
            mode: parts.mode,
            telemetry: parts.telemetry,
            cameraPosition: parts.cameraPosition
        )
    }

    /// What the short initializer passes to the full one. Internal so a test can check it: the Kotlin
    /// scanner keeps these private.
    static func usualParts(
        position: AVCaptureDevice.Position,
        mode: ParsingMode
    ) -> (recognizer: MrzTextRecognizer, mode: ParsingMode, telemetry: TelemetrySink, cameraPosition: Int64) {
        (
            recognizer: VisionMrzTextRecognizer(),
            mode: mode,
            telemetry: TelemetrySinkRegistry.shared.current,
            // Apple's raw value, which the Kotlin scanner takes: back 1, front 2.
            cameraPosition: Int64(position.rawValue)
        )
    }
}
