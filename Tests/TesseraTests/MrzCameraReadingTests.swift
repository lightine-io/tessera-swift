import Foundation
import Testing
@testable import Tessera

/// `MrzCameraReading`, driven by a fake `MrzCameraScanner` written in Swift: the tests send results into the
/// scanner's flow and the real Kotlin read turns them into updates and one ending. No camera is opened.
/// The Kotlin read runs on the main queue, so these tests are `@MainActor`.
@MainActor
struct MrzCameraReadingTests {
    // The project's own TD3 specimen (country "UTO" = fictional Utopia): synthetic, not real document data.
    private static let specimenLines = [
        "P<UTOSPECIMEN<<ALEX<MORGAN<<<<<<<<<<<<<<<<<<",
        "T220001293UTO9003152F3403141S98765432<<<<<20",
    ]

    private static func quality(_ tag: Int32) -> ScanQuality {
        ScanQuality(mrzRegionFound: true, ocrConfidence: nil, recognizedLineCount: tag)
    }

    private static func decoded() -> MrzScanResultDecoded {
        let now = KotlinInstant.companion.fromEpochMilliseconds(
            epochMilliseconds: Int64((Date().timeIntervalSince1970 * 1000).rounded()))
        let parse = ManualMrzReader.shared.read(lines: specimenLines, referenceTime: now)
        return MrzScanResultDecoded(
            parse: parse,
            recognizedText: RecognizedText(lines: specimenLines.map { RecognizedLine(text: $0, confidence: nil) }),
            quality: quality(2),
            fillerPadding: nil)
    }

    /// A capture error that does not end the session: an update of the read.
    private static func frameError(_ tag: Int32) -> MrzScanResultCaptureError {
        MrzScanResultCaptureError(
            error: CameraErrorOcrFailed(message: "synthetic"), quality: quality(tag), endsSession: false)
    }

    private static func settings(
        agreeingFrames: Int32 = 2, timeoutMillis: Int64? = nil, accepted: Set<DocumentCategory>? = nil
    ) throws -> MrzCameraReadSettings {
        var builder = MrzCameraReadSettings.Builder().agreeingFrames(count: agreeingFrames)
        if let timeoutMillis { builder = builder.timeoutMillis(millis: timeoutMillis) }
        if let accepted { builder = builder.acceptedDocumentTypes(types: accepted) }
        return try builder.build()
    }

    /// Reads every update until the stream finishes.
    private static func drain(_ reading: MrzCameraReading) async -> [MrzCameraReadSnapshot] {
        var all: [MrzCameraReadSnapshot] = []
        for await update in reading.updates { all.append(update) }
        return all
    }

    /// Waits until the read listens to the scanner's results. A bounded wait, not a fixed sleep.
    private static func listening(_ scanner: FakeScanner) async throws {
        let deadline = Date().addingTimeInterval(30)
        while !scanner.isCollected {
            try #require(Date() < deadline, "the read never started listening")
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: updates

    /// A frame that ends the session: the read ends as `cameraFailed`, after every result sent before it.
    private static func sessionEnd() -> MrzScanResultCaptureError {
        MrzScanResultCaptureError(
            error: CameraErrorCameraUnavailable(message: "synthetic"), quality: quality(0), endsSession: true)
    }

    @Test func updatesArriveInOrderThenTheStreamFinishesAfterTheEnding() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner, settings: try Self.settings(agreeingFrames: 3))
        let consumer = Task { await Self.drain(reading) }
        try await Self.listening(scanner)
        for tag in Int32(1)...6 { scanner.flow.send(Self.frameError(tag)) }
        scanner.flow.send(Self.sessionEnd())
        let updates = await consumer.value // returns only when the stream finishes
        #expect(updates.compactMap { $0.quality?.recognizedLineCount } == Array(1...6))
        #expect(updates.map(\.framesAnalysed) == Array(1...6))
        #expect(updates.allSatisfy { $0.error != nil && $0.threshold == 3 })
        #expect(reading.isEnded, "the stream finishes only after the ending was recorded")
        guard case .cameraFailed = await reading.ending else { Issue.record("expected cameraFailed"); return }
    }

    @Test func nothingBeforeTheConsumerStartsIsLost() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner)
        try await Self.listening(scanner)
        for tag in Int32(1)...4 { scanner.flow.send(Self.frameError(tag)) }
        scanner.flow.send(Self.sessionEnd())
        _ = await reading.ending
        // The consumer starts only now, after the ending: it still gets all four, in order.
        let updates = await Self.drain(reading)
        #expect(updates.compactMap { $0.quality?.recognizedLineCount } == Array(1...4))
    }

    @Test func aReadingOutsideTheAcceptedKindsIsAnUpdateAndTheReadGoesOn() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(
            scanner: scanner,
            // The time limit is only a safety net, so a broken read cannot hang the run. Tests run in
            // parallel on one main queue; on a busy CI machine 20 seconds was not enough (TES-413).
            settings: try Self.settings(timeoutMillis: 120_000, accepted: [DocumentCategory.identityCard]))
        try await Self.listening(scanner)
        let frame = Self.decoded() // a passport
        scanner.flow.send(frame)
        scanner.flow.send(frame) // the notice comes once the frames agree
        let consumer = Task { () -> MrzCameraReadSnapshot? in
            for await update in reading.updates where update.notAccepted != nil { return update }
            return nil
        }
        let update = await consumer.value
        if update == nil {
            Issue.record("the read ended before the notice: \(await reading.ending)")
            return
        }
        let kind = try #require(update?.notAccepted as? NotAcceptedKindOfCategory)
        #expect(kind.category === DocumentCategory.passport)
        #expect(!reading.isEnded)
        reading.cancel()
        guard case .cancelled = await reading.ending else { Issue.record("expected cancelled"); return }
    }

    // MARK: endings

    @Test func agreeingFramesEndTheReadAsCompleteOrPartialMatchingTheParse() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner, settings: try Self.settings(agreeingFrames: 2))
        try await Self.listening(scanner)
        let frame = Self.decoded()
        scanner.flow.send(frame)
        scanner.flow.send(frame)
        let ending = await reading.ending
        switch ending {
        case let .complete(document, decoded):
            #expect(decoded.parse is ParseResult.Success)
            #expect(document === (decoded.parse as? ParseResult.Success)?.document)
        case let .partial(document, decoded):
            #expect(decoded.parse is ParseResult.PartialSuccess)
            #expect(document === (decoded.parse as? ParseResult.PartialSuccess)?.document)
        default:
            Issue.record("expected complete or partial, got \(ending)")
        }
        #expect(reading.isEnded)
        #expect(scanner.stopCount == 1, "the read stops its scanner once, at the ending")
        #expect(!ending.description.contains("SPECIMEN"), "no document value in a description")
    }

    @Test func aSessionEndingErrorEndsTheReadAsCameraFailed() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner)
        try await Self.listening(scanner)
        scanner.flow.send(MrzScanResultCaptureError(
            error: CameraErrorPermissionDenied(message: "synthetic"), quality: Self.quality(0), endsSession: true))
        guard case let .cameraFailed(error) = await reading.ending else { Issue.record("expected cameraFailed"); return }
        #expect(error is CameraErrorPermissionDenied)
    }

    @Test func aResultStreamThatFinishesEndsTheReadAsCameraFailed() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner)
        try await Self.listening(scanner)
        scanner.flow.complete()
        guard case let .cameraFailed(error) = await reading.ending else { Issue.record("expected cameraFailed"); return }
        #expect(error is CameraErrorCameraUnavailable)
    }

    @Test func theTimeLimitEndsTheReadAsTimedOut() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner, settings: try Self.settings(timeoutMillis: 150))
        guard case .timedOut = await reading.ending else { Issue.record("expected timedOut"); return }
        #expect(reading.isEnded)
        #expect(await Self.drain(reading).isEmpty)
    }

    @Test func cancelEndsTheReadAsCancelledAndIsSafeToRepeat() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner)
        reading.cancel(); reading.cancel()
        guard case .cancelled = await reading.ending else { Issue.record("expected cancelled"); return }
        reading.cancel() // after the ending: nothing happens
        #expect(reading.isEnded)
        #expect(scanner.stopCount <= 1)
    }

    @Test func resultFromTwoTasksGivesTheSameEnding() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner, settings: try Self.settings(agreeingFrames: 2))
        try await Self.listening(scanner)
        let first = Task { await reading.result() }
        let second = Task { await reading.ending }
        try await Task.sleep(nanoseconds: 50_000_000)
        let frame = Self.decoded()
        scanner.flow.send(frame)
        scanner.flow.send(frame)
        let a = await first.value
        let b = await second.value
        #expect(a.description == b.description)
        guard case let .complete(docA, _) = a, case let .complete(docB, _) = b else {
            // A partial parse is also one ending, seen twice.
            if case let .partial(docA, _) = a, case let .partial(docB, _) = b { #expect(docA === docB); return }
            Issue.record("expected the same complete or partial ending twice, got \(a) and \(b)")
            return
        }
        #expect(docA === docB)
    }

    @Test func cancellingTheTaskOfResultCancelsTheRead() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner)
        let task = Task { await reading.result() }
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(!reading.isEnded)
        task.cancel()
        guard case .cancelled = await task.value else { Issue.record("expected cancelled"); return }
    }

    @Test func cancellingTheTaskOfAnUpdatesLoopDoesNotCancelTheRead() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner)
        let loop = Task { for await _ in reading.updates {} }
        try await Task.sleep(nanoseconds: 50_000_000)
        loop.cancel()
        await loop.value
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!reading.isEnded)
        reading.cancel()
        _ = await reading.ending
    }

    // MARK: handle and scanner

    @Test func cancelReachesTheHandleOnce() {
        let handle = FakeReadHandle()
        let reading = MrzCameraReading { _ in handle }
        reading.cancel(); reading.cancel(); reading.cancel()
        #expect(handle.cancelCount == 1)
        #expect(reading.scanner == nil, "a read with a handle that is not the short form's has no scanner")
    }

    @Test func theShortFormExposesItsScannerUntilTheEnding() async throws {
        let reading = MrzCameraReading.start()
        #expect(reading.scanner != nil)
        reading.cancel()
        _ = await reading.ending
        #expect(reading.isEnded)
        #expect(reading.scanner == nil, "the read has closed its scanner by the ending")
    }

    @Test func aReadWithYourOwnScannerHasNoScannerProperty() async throws {
        let scanner = FakeScanner()
        let reading = MrzCameraReading.start(scanner: scanner)
        #expect(reading.scanner == nil)
        reading.cancel()
        _ = await reading.ending
    }
}

// MARK: - Fakes

private final class FakeReadHandle: NSObject, MrzCameraReadHandle, @unchecked Sendable {
    private let cancels = Locked(0)
    var cancelCount: Int { cancels.withLock { $0 } }
    var isEnded: Bool { false }
    func cancel() { cancels.withLock { $0 += 1 } }
}

/// A scanner that does nothing but hold a flow the tests send into and count `start()` and `stop()`.
private final class FakeScanner: NSObject, MrzCameraScanner, @unchecked Sendable {
    let flow = FakeFlow()
    private let counts = Locked((starts: 0, stops: 0))
    var startCount: Int { counts.withLock { $0.starts } }
    var stopCount: Int { counts.withLock { $0.stops } }
    /// Whether the read is listening to `results`: it listens before it starts the scanner.
    var isCollected: Bool { flow.isCollected && startCount > 0 }

    func start() { counts.withLock { $0.starts += 1 } }
    func stop() { counts.withLock { $0.stops += 1 } }
    var results: any Kotlinx_coroutines_coreFlow { flow }
}

/// A Kotlin `Flow` written in Swift: `collect` hands every value sent to it to the collector, on its own
/// thread, until `complete()`.
private final class FakeFlow: NSObject, Kotlinx_coroutines_coreFlow, @unchecked Sendable {
    private enum Event: @unchecked Sendable { case value(Any?), complete }
    private let events: AsyncStream<Event>
    private let input: AsyncStream<Event>.Continuation
    private let collecting = Locked(false)

    override init() {
        (events, input) = AsyncStream.makeStream(of: Event.self)
    }

    func send(_ value: Any?) { input.yield(.value(value)) }
    func complete() { input.yield(.complete) }
    var isCollected: Bool { collecting.withLock { $0 } }

    func collect(collector: any Kotlinx_coroutines_coreFlowCollector) async throws {
        collecting.withLock { $0 = true }
        for await event in events {
            switch event {
            case .complete: return
            case let .value(value): try await collector.emit(value: value)
            }
        }
    }
}
