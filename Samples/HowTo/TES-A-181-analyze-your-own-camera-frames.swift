// Sample for TES-A-181 "Analyze your own camera frames on iOS".
// Each region is one code block of the page, as published. scripts/check-samples.py compares them.
// skip TES-A-181 block 1: Package.swift dependency lines

// region TES-A-181 block 2
import AVFoundation
import Foundation
import Tessera

func referenceNow() -> KotlinInstant {
    KotlinInstant.companion.fromEpochMilliseconds(
        epochMilliseconds: Int64((Date().timeIntervalSince1970 * 1000).rounded())
    )
}
// endregion

// region TES-A-181 block 3
struct OwnFrame: @unchecked Sendable {
    let buffer: CMSampleBuffer
}

actor OwnFrameReader {
    private let recognizer: VisionMrzTextRecognizer
    private let analyzer: MrzFrameAnalyzer<AnyObject>
    private let consensus = try! MrzDecodeConsensus(threshold: 2)   // a fixed, valid threshold
    private var busy = false
    private(set) var note = "Looking for an MRZ"
    private(set) var confirmed: MrzScanResultDecoded?

    init() {
        let recognizer = VisionMrzTextRecognizer()
        self.recognizer = recognizer
        analyzer = MrzFrameAnalyzer<AnyObject>(
            recognizer: recognizer,
            mode: ParsingMode.lenient,
            telemetry: NoOpTelemetrySink(),
            referenceTimeProvider: { @Sendable in referenceNow() }
        )
    }

    func close() { recognizer.close() }
}
// endregion

extension OwnFrameReader {
    // region TES-A-181 block 4
    func offer(_ frame: OwnFrame) async {
        if busy || confirmed != nil { return }   // skip a frame while the last one is still being read
        busy = true
        defer { busy = false }
        guard let result = try? await analyzer.analyse(frame: frame.buffer) else { return }
        note = describe(result)
        if let decoded = result as? MrzScanResultDecoded, !(decoded.parse is ParseResult.Failure) {
            accept(decoded)
        }
    }
    // endregion

    // region TES-A-181 block 5
    private func describe(_ result: MrzScanResult) -> String {
        let lines = result.quality.recognizedLineCount
        switch result {
        case let decoded as MrzScanResultDecoded:
            return decoded.parse is ParseResult.Failure ? "MRZ-shaped text, not parseable" : "Read one frame"
        case is MrzScanResultNoMrzFound:
            return "No MRZ in this frame (\(lines) text lines)"
        case let failed as MrzScanResultCaptureError:
            return "Could not read: \(failed.error.code)"
        default:
            return ""
        }
    }
    // endregion

    // region TES-A-181 block 6
    private func accept(_ decoded: MrzScanResultDecoded) {
        switch consensus.offer(decoded: decoded) {
        case let verdict as ConsensusVerdictConfirmed:
            confirmed = verdict.decoded
            note = "Confirmed"
        case let verdict as ConsensusVerdictGathering:
            note = "Gathering \(verdict.agreement) of \(verdict.threshold)"
        default:
            break
        }
    }
    // endregion
}

// region TES-A-181 block 7
final class FrameSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let reader: OwnFrameReader

    init(reader: OwnFrameReader) { self.reader = reader }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let frame = OwnFrame(buffer: sampleBuffer)
        let reader = reader
        Task { await reader.offer(frame) }
    }
}

func attach(_ source: FrameSource, to session: AVCaptureSession, queue: DispatchQueue) {
    let output = AVCaptureVideoDataOutput()
    output.setSampleBufferDelegate(source, queue: queue)
    if session.canAddOutput(output) { session.addOutput(output) }
}
// When you are done: await reader.close()
// endregion
