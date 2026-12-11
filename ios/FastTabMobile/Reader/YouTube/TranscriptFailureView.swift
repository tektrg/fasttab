import SwiftUI

/// Shown instead of the reader when a YouTube transcript can't be loaded.
struct TranscriptFailureView: View {
    /// What the view offers besides "Open in YouTube".
    enum Action: Equatable {
        /// Trying again could help (network, rate limit).
        case retry
        /// A permanent no.
        case none

        init(_ failure: TranscriptReaderError) {
            switch failure {
            case .unavailable: self = .retry
            case .noTranscript, .needsSignIn: self = .none
            }
        }
    }

    let failure: TranscriptReaderError
    let videoURL: URL
    /// Loads the transcript again.
    let retry: () -> Void

    var body: some View {
        VStack(spacing: DS.Space.md) {
            Image(systemName: "captions.bubble")
                .font(.largeTitle)
                .foregroundStyle(DS.Style.secondary)
            Text(failure.localizedDescription)
                .font(.headline)
                .multilineTextAlignment(.center)
            switch Action(failure) {
            case .retry:
                Button("Try again", action: retry)
                    .buttonStyle(.borderedProminent)
            case .none:
                EmptyView()
            }
            Button {
                UIApplication.shared.open(videoURL)
            } label: {
                Label("Open in YouTube", systemImage: "play.rectangle")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(DS.Space.lg)
    }
}
