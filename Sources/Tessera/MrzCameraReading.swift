import Foundation
import TesseraCore

/// A running camera read of an MRZ, as Swift values: an `AsyncStream` of updates and one awaitable ending.
///
/// **Experimental.** The one-call camera read can change in any release, including this type and its
/// two helpers (``MrzCameraReadSnapshot``, ``MrzCameraReadFinish``). On the Kotlin side it is marked
/// `ExperimentalTesseraCameraApi`.
///
/// The Kotlin read runs the camera, waits until enough frames agree on one document, and ends. This type
/// draws nothing and asks for no permission: your app holds camera access first (a missing permission
/// ends the read as ``MrzCameraReadFinish/cameraFailed(error:)``). It turns the read's callbacks into
/// `async` Swift, the same way ``ChipReading`` does for a chip read, so updates and the ending are Swift
/// values and you never touch a Kotlin observer.
///
/// The shortest use. The read makes its own scanner and closes it at the ending; ``scanner`` gives it to
/// you for a live preview until then:
///
/// ```swift
/// let reading = MrzCameraReading.start()
/// for await update in reading.updates { progress = Double(update.agreement) / Double(update.threshold) }
/// switch await reading.ending {
/// case .complete(let document, _): use(document)
/// case .partial(let document, _): review(document)
/// case .cameraFailed, .cancelled, .timedOut: break
/// case .other: break
/// }
/// ```
///
/// With a scanner you made yourself (you close it):
///
/// ```swift
/// let scanner = AVCaptureMrzScanner(mode: .strict)
/// let reading = MrzCameraReading.start(scanner: scanner)
/// ```
///
/// **One ending.** Every read ends once, after its last update. ``ending`` is safe to await from several
/// tasks, before or after the ending happened. ``updates`` finishes right after the ending.
///
/// **No update is lost.** Updates are buffered from the moment `start` returns, so a consumer that starts
/// its `for await` later still sees all of them, in order. The buffer has no limit, so a slow consumer never
/// makes the read wait. The Kotlin read begins on the next turn of the main queue and calls back on the main
/// thread, so nothing comes before `start` returns.
///
/// **Main actor.** Both `start` functions are `@MainActor`: the Kotlin read must be started on the main
/// thread. Everything else is safe from any thread, except ``scanner``, which is `@MainActor`.
///
/// **Sendable.** The Kotlin objects inside the snapshots and the ending are not `Sendable`, and this package
/// does not add a conformance to types it does not own. ``MrzCameraReadSnapshot`` and ``MrzCameraReadFinish``
/// are `@unchecked Sendable` instead: they hold Kotlin objects that are final and read-only once built. The
/// ending of a finished read holds the document the frames agreed on: handle it as you handle any document
/// data. No `description` of this package's types prints a document value.
///
/// **Cancelling.** Cancelling the Swift `Task` that iterates `updates` or awaits `ending` does not cancel
/// the read. Call ``cancel()``, or await ``result()``, which cancels the read when its task is cancelled.
/// There is no lifecycle owner on iOS, so nothing ends the read when your screen goes away: cancel it in
/// teardown (for example `.onDisappear`, or `deinit`). Dropping the last reference to a `MrzCameraReading`
/// does not cancel the read either.
///
/// **Reader, not oracle.** ``MrzCameraReadFinish/complete(document:decoded:)`` and
/// ``MrzCameraReadFinish/partial(document:decoded:)`` say that frames agreed on a reading and how it
/// parsed. They say nothing about whether the document is genuine. A reading of a kind outside the accepted
/// kinds does not end the read: the update says so (``MrzCameraReadSnapshot/notAccepted``).
///
/// - Since: 1.2.0
public final class MrzCameraReading: @unchecked Sendable {
    // `@unchecked`: `core` is `Sendable`; `ownedHandle` is a Kotlin object that only the `@MainActor`
    // property `scanner` reads, and its own `scanner` field is `@Volatile` on the Kotlin side.
    private let core: ChipReadingCore<MrzCameraReadSnapshot, MrzCameraReadFinish>
    private let ownedHandle: AVCaptureMrzReadHandle?

    /// The updates of the read, in order. Finishes right after the ending.
    ///
    /// Each read of this property returns the same stream, and a stream has one consumer: if two loops
    /// share it, each update goes to one of them. To watch from several places, loop once and forward the
    /// values, and use ``ending`` for the end.
    public let updates: AsyncStream<MrzCameraReadSnapshot>

    /// Starts a camera read on a scanner your app made, for example an `AVCaptureMrzScanner`.
    ///
    /// The read starts the scanner and stops it once at the ending, before you hear the ending. It never
    /// closes it: you made it, you close it. Use one read per scanner at a time.
    ///
    /// - Parameters:
    ///   - scanner: The scanner to run. Enable its preview and the like yourself.
    ///   - settings: How the read behaves: how many frames must agree, the time limit, the accepted kinds
    ///     of document. `nil` uses the Kotlin defaults.
    /// - Returns: The running read. A read that cannot start still returns: its ending says why.
    @MainActor
    public static func start(
        scanner: any MrzCameraScanner,
        settings: MrzCameraReadSettings? = nil
    ) -> MrzCameraReading {
        let resolved = resolve(settings)
        return MrzCameraReading { observer in
            AVCaptureMrzRead.shared.start(scanner: scanner, observer: observer, settings: resolved)
        }
    }

    /// Starts a camera read with a scanner of its own. The read makes an `AVCaptureMrzScanner` (lenient
    /// parsing), runs it, and closes it at the ending. This is the shortest read.
    ///
    /// ``scanner`` gives you that scanner for the live preview, the torch and the focus, until the read
    /// ends. If the scanner cannot be made, the read ends as ``MrzCameraReadFinish/cameraFailed(error:)``.
    ///
    /// - Parameter settings: As in ``start(scanner:settings:)``.
    /// - Returns: The running read.
    @MainActor
    public static func start(settings: MrzCameraReadSettings? = nil) -> MrzCameraReading {
        let resolved = resolve(settings)
        return MrzCameraReading { observer in
            AVCaptureMrzRead.shared.start(observer: observer, settings: resolved)
        }
    }

    /// The settings to use: yours, or the Kotlin defaults (an empty builder). Building the defaults
    /// cannot fail; a failure here would be a bug in the framework.
    private static func resolve(_ settings: MrzCameraReadSettings?) -> MrzCameraReadSettings {
        if let settings { return settings }
        do {
            return try MrzCameraReadSettings.Builder().build()
        } catch {
            preconditionFailure("The default camera read settings did not build: \(error)")
        }
    }

    /// Builds a read from anything that starts one with an observer and returns its handle. Internal so
    /// the tests can start a fake. Must be called on the main thread when it starts a real read.
    init(starter: (any MrzCameraReadObserver) -> any MrzCameraReadHandle) {
        let core = ChipReadingCore<MrzCameraReadSnapshot, MrzCameraReadFinish>()
        self.core = core
        self.updates = core.updates
        let observer = MrzCameraReadObserverBridge(core)
        // Keep the observer until the ending, then let it go. Held before the start call.
        core.retain(observer)
        let handle = starter(observer)
        self.ownedHandle = handle as? AVCaptureMrzReadHandle
        core.attach(cancelAction: { handle.cancel() })
    }

    /// The scanner the read made for itself, for the live preview, the torch and the focus. `nil` when you
    /// passed your own scanner, when the scanner could not be made, and after the ending (the read has
    /// closed it by then).
    @MainActor
    public var scanner: AVCaptureMrzScanner? {
        ownedHandle?.scanner
    }

    /// Whether the read has ended. `true` from the moment the ending is recorded, which is also when
    /// ``updates`` finishes.
    public var isEnded: Bool {
        core.isEnded
    }

    /// The one ending of the read. Waits until it happens, and returns at once if it already did.
    ///
    /// Safe to await from several tasks. Cancelling the awaiting task does not cancel the read and does
    /// not end the wait: use ``result()`` for that.
    public var ending: MrzCameraReadFinish {
        get async { await core.awaitEnding() }
    }

    /// The one ending, like ``ending``, and the read is cancelled if the calling task is cancelled.
    ///
    /// This is the natural call in a SwiftUI `.task`: leaving the screen ends the task, and the task ends
    /// the read. After a cancel the ending is ``MrzCameraReadFinish/cancelled``.
    public func result() async -> MrzCameraReadFinish {
        await withTaskCancellationHandler {
            await core.awaitEnding()
        } onCancel: {
            core.cancel()
        }
    }

    /// Asks the read to stop. The ending then is ``MrzCameraReadFinish/cancelled``, unless the frames
    /// already agreed or the time already ran out.
    ///
    /// Safe to call more than once, from any thread, and after the read ended: the reader gets one
    /// request, and later calls do nothing.
    public func cancel() {
        core.cancel()
    }
}

/// One step of a camera read, as a Swift value: a frame was analysed, or an error that did not end the
/// session came. It holds no document value.
///
/// Experimental: see ``MrzCameraReading``.
///
/// - Since: 1.2.0
public struct MrzCameraReadSnapshot: @unchecked Sendable, CustomStringConvertible {
    /// How many frames agree on the leading reading so far; they need not follow each other.
    public let agreement: Int
    /// How many agreeing frames end the read.
    public let threshold: Int
    /// How many frames the read has analysed so far.
    public let framesAnalysed: Int
    /// What the camera pipeline saw in this step, if it says.
    public let quality: ScanQuality?
    /// An error of this step that did not end the session (for example one frame the recognizer failed
    /// on). An error that ends the session is the ending, never an update.
    public let error: (any CameraError)?
    /// Set when this step read a document of a kind the accepted kinds do not include. The read goes on.
    /// It holds the kind only, never a document value.
    public let notAccepted: (any NotAcceptedKind)?

    let raw: MrzCameraReadUpdate

    init(_ update: MrzCameraReadUpdate) {
        raw = update
        agreement = Int(update.agreement)
        threshold = Int(update.threshold)
        framesAnalysed = Int(update.framesAnalysed)
        quality = update.quality
        error = update.error
        notAccepted = update.notAccepted
    }

    /// Counts and codes only; never a document value.
    public var description: String { raw.description() }
}

/// How a camera read ended, as a Swift value. Every read has exactly one ending.
///
/// ``complete(document:decoded:)`` and ``partial(document:decoded:)`` say that frames agreed on a reading
/// and how it parsed; they say nothing about whether the document is genuine. The other cases say that the
/// camera failed, the app cancelled, or the time ran out.
///
/// May gain cases in a later release: keep a branch for ``other(_:)`` (or a `default`) so a new case
/// does not stop your app compiling. Experimental: see ``MrzCameraReading``.
///
/// `description` and `debugDescription` print the case and the parse variant only, never a document value.
/// The associated values do hold the document: do not print them.
///
/// - Since: 1.2.0
public enum MrzCameraReadFinish: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Enough frames agreed on a reading that parsed with no validation failure. The document is as read,
    /// verbatim.
    case complete(document: MrzDocument, decoded: MrzScanResultDecoded)
    /// Enough frames agreed on a reading that parsed, but the validator found at least one failure in it
    /// (a check digit that does not match, for example). The document is as read; the failures are in the
    /// metadata of `decoded`'s parse.
    case partial(document: MrzDocument, decoded: MrzScanResultDecoded)
    /// The camera session ended with an error: no permission, no camera, or a capture failure.
    case cameraFailed(error: any CameraError)
    /// The app cancelled the read.
    case cancelled
    /// The time limit passed before enough frames agreed.
    case timedOut
    /// An ending this package does not know yet (a newer Kotlin library). Its `description` is safe to log.
    case other(MrzCameraReadEnding)

    init(_ ending: MrzCameraReadEnding) {
        switch ending {
        case let complete as MrzCameraReadEnding.Complete:
            self = .complete(document: complete.document, decoded: complete.decoded)
        case let partial as MrzCameraReadEnding.Partial:
            self = .partial(document: partial.document, decoded: partial.decoded)
        case let failed as MrzCameraReadEnding.CameraFailed:
            self = .cameraFailed(error: failed.error)
        case is MrzCameraReadEnding.Cancelled:
            self = .cancelled
        case is MrzCameraReadEnding.TimedOut:
            self = .timedOut
        default:
            self = .other(ending)
        }
    }

    /// The case and the parse variant or error code only; never a document value.
    public var description: String {
        switch self {
        case let .complete(_, decoded): return "complete(\(decoded.description()))"
        case let .partial(_, decoded): return "partial(\(decoded.description()))"
        case let .cameraFailed(error): return "cameraFailed(\(error.code))"
        case .cancelled: return "cancelled"
        case .timedOut: return "timedOut"
        case let .other(ending): return "other(\(String(describing: ending)))"
        }
    }

    /// The same text as `description`.
    public var debugDescription: String { description }
}

/// The Kotlin observer: converts each callback to a Swift value and hands it to the core. Its only state
/// is the core, which is `Sendable`. The core lets go of it at the ending.
final class MrzCameraReadObserverBridge: NSObject, MrzCameraReadObserver, Sendable {
    private let core: ChipReadingCore<MrzCameraReadSnapshot, MrzCameraReadFinish>

    init(_ core: ChipReadingCore<MrzCameraReadSnapshot, MrzCameraReadFinish>) {
        self.core = core
    }

    func onUpdate(update_ update: MrzCameraReadUpdate) {
        core.deliver(MrzCameraReadSnapshot(update))
    }

    func onEnding(ending_ ending: MrzCameraReadEnding) {
        core.finish(MrzCameraReadFinish(ending))
    }
}
