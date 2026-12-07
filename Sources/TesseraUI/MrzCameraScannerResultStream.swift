import Tessera

extension MrzCameraScanner {
    /// The scanner's results as a Swift `AsyncStream`: the same as ``resultUpdates``, which lives in the
    /// `Tessera` product, so an app with its own screen does not need `TesseraUI` for it.
    ///
    /// Deprecated since 1.2.0 and removed in the next major version. It keeps the same behaviour
    /// (order, buffering, cancellation): it returns ``resultUpdates``.
    ///
    /// - Since: 0.5.3
    @available(*, deprecated, message: "Use resultUpdates from the Tessera product")
    public var resultStream: AsyncStream<any MrzScanResult> {
        resultUpdates
    }
}
