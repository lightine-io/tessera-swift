// Sample for TES-A-143 "Read your first MRZ on iOS with the headless camera": ContentView.swift.
// The target builds in the Swift 5 language mode, as step 2 of the page sets it.
// Each region is one code block of the page, as published. scripts/check-samples.py compares them.
// Blocks 1 and 4 are not code: the specimen and the expected output.
// Experimental: the one-call camera read can change in any release.

// region TES-A-143 block 2
import SwiftUI
import Tessera

struct ContentView: View {
    @State private var note = "Point the camera at the MRZ"
    @State private var reading: MrzCameraReading?

    var body: some View {
        Text(note)
            .task { await read() }
            .onDisappear { reading?.cancel() }   // nothing ends the read when the screen goes away
    }

    @MainActor
    private func read() async {
        let reading = MrzCameraReading.start()   // makes its own scanner; the camera permission is yours
        self.reading = reading
        for await update in reading.updates {
            note = "Matching frames: \(update.agreement) of \(update.threshold)"
        }
        switch await reading.ending {
        case let .complete(document, _):
            note = "Read"
            use(document)
        case let .partial(document, _):
            note = "Read, with validation failures to look at"
            use(document)
        case let .cameraFailed(error):
            note = "Camera: \(error.code)"
        case .cancelled:
            note = "Stopped"
        case .timedOut:
            note = "Nothing matched in time"
        case .other:
            note = "The read ended"
        }
    }

    private func use(_ document: MrzDocument) {
        // Hand the document to your own code.
    }
}
// endregion

// skip TES-A-143 block 3: a three-line fragment that replaces the body of use(_:), not a file
