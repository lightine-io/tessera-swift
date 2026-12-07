import Foundation
import Testing
import Tessera
@testable import TesseraUI

/// The deprecated `resultStream` still delivers what `resultUpdates` does, until it is removed in the next
/// major version. The stream's own behaviour (order, buffering, cancellation) is tested in `TesseraTests`.
@MainActor
struct DeprecatedResultStreamTests {
    @Test func resultStreamStillDeliversTheScannersResults() async throws {
        let scanner = FlowScanner()
        let tags = Locked<[Int32]>([])
        let consumer = Task { @MainActor in
            for await result in scanner.resultStream {
                if let error = result as? MrzScanResultCaptureError {
                    tags.withLock { $0.append(error.quality.recognizedLineCount) }
                }
            }
        }
        for tag in Int32(1)...3 {
            scanner.flow.send(MrzScanResultCaptureError(
                error: CameraErrorOcrFailed(message: "synthetic"),
                quality: ScanQuality(mrzRegionFound: false, ocrConfidence: nil, recognizedLineCount: tag)
            ))
        }
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline, tags.withLock({ $0.count }) < 3 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        consumer.cancel()

        #expect(tags.withLock { $0 } == [1, 2, 3])
    }
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private final class FlowScanner: NSObject, MrzCameraScanner, @unchecked Sendable {
    let flow = FlowToSend()
    func start() {}
    func stop() {}
    var results: any Kotlinx_coroutines_coreFlow { flow }
}

private final class FlowToSend: NSObject, Kotlinx_coroutines_coreFlow, @unchecked Sendable {
    private struct Value: @unchecked Sendable { let value: Any? }
    private let events: AsyncStream<Value>
    private let input: AsyncStream<Value>.Continuation

    override init() {
        (events, input) = AsyncStream.makeStream(of: Value.self)
    }

    func send(_ value: Any?) { input.yield(Value(value: value)) }

    func collect(collector: any Kotlinx_coroutines_coreFlowCollector) async throws {
        for await event in events { try await collector.emit(value: event.value) }
    }
}
