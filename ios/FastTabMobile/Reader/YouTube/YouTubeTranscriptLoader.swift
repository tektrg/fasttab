import Foundation
import IndieAccount
import IndiePowerUps
import IndieTranscripts
import os

/// Loads a YouTube video's transcript (phone first, theindie-api as signed-in fallback) and builds the reader article.
/// Closures are the seams tests stub; `live` talks to the real server.
struct YouTubeTranscriptLoader: Sendable {
    var fetchTranscript: @Sendable (_ videoID: String, _ lang: String?) async throws -> Transcript
    /// Best effort: the channel name for the byline, nil when unknown.
    var fetchChannel: @Sendable (_ videoURL: URL) async -> String?
    /// On-device YouTube fetch, tried first. nil: server only.
    var fetchOnDevice: (@Sendable (_ videoID: String, _ lang: String) async throws -> Transcript)?
    /// Fire-and-forget: offers an on-device transcript to the server cache.
    var uploadTranscript: (@Sendable (_ transcript: Transcript, _ requestedLang: String) async throws -> Void)?
    /// A theindie session token is on this phone. Gates only the server fallback and the cache upload.
    var isSignedIn: @Sendable () -> Bool

    /// The server's default when no lang is sent (theindie-api routes/youtube.ts).
    static let serverDefaultLang = "en"
    private static let log = Logger(subsystem: "app.theindie.FastTabMobile", category: "transcript")

    init(fetchTranscript: @escaping @Sendable (_ videoID: String, _ lang: String?) async throws -> Transcript,
         fetchChannel: @escaping @Sendable (_ videoURL: URL) async -> String?,
         fetchOnDevice: (@Sendable (_ videoID: String, _ lang: String) async throws -> Transcript)? = nil,
         uploadTranscript: (@Sendable (_ transcript: Transcript, _ requestedLang: String) async throws -> Void)? = nil,
         isSignedIn: @escaping @Sendable () -> Bool = { true }) {
        self.fetchTranscript = fetchTranscript
        self.fetchChannel = fetchChannel
        self.fetchOnDevice = fetchOnDevice
        self.uploadTranscript = uploadTranscript
        self.isSignedIn = isSignedIn
    }

    // TODO(aiReformat): when theindie-api gains a reformat endpoint, add a `reformat` seam here,
    // gated by `PowerUpGate.isEnabled(.aiReformat)` and a server capability check. No UI until then.
    static let supportsAIReformat = false

    func article(url: URL, videoID: String, title: String) async throws -> ReaderArticle {
        async let channel = fetchChannel(url)
        let transcript = try await transcript(videoID: videoID, lang: Self.preferredLang())
        return TranscriptArticleBuilder.article(
            from: transcript, url: url, videoID: videoID, title: title, channel: await channel)
    }

    /// What happens after the phone's own YouTube fetch. Pure: the order lives here.
    enum Step: Equatable {
        /// Done; signed out, so nothing is shared.
        case done
        /// Done; offer the phone's copy to the server cache in the background.
        case uploadToCache
        /// Ask the server (shared cache); if it fails too, show `orElse` (see `finalError`).
        case tryServer(orElse: TranscriptError)
        case fail(TranscriptError)
    }

    static func afterDeviceSuccess(signedIn: Bool) -> Step { signedIn ? .uploadToCache : .done }

    static func afterDeviceFailure(_ error: Error, signedIn: Bool) -> Step {
        let mapped = deviceError(error)
        return signedIn ? .tryServer(orElse: mapped) : .fail(mapped)
    }

    /// Both failed: the phone's reason wins (it talked to YouTube directly), unless the
    /// server knows the video has no captions.
    static func finalError(device: TranscriptError, server: Error) -> TranscriptError {
        (server as? TranscriptError) == .noCaptions ? .noCaptions : device
    }

    /// On-device errors in the reader's vocabulary. Anything else reads as "unavailable, retry".
    static func deviceError(_ error: Error) -> TranscriptError {
        switch error as? YouTubeCaptionError {
        case .noCaptions?: return .noCaptions
        case .loginRequired?: return .loginRequired
        default: return .server(status: 502)
        }
    }

    /// Phone first, no account needed: YouTube on-device. Signed in, the server is the fallback
    /// and the phone's copy goes to its shared cache. No on-device fetcher (fixtures): server only.
    func transcript(videoID: String, lang: String?) async throws -> Transcript {
        guard let fetchOnDevice else { return try await fetchTranscript(videoID, lang) }
        let requestedLang = lang ?? Self.serverDefaultLang
        let signedIn = isSignedIn()
        do {
            let transcript = try await fetchOnDevice(videoID, requestedLang)
            if Self.afterDeviceSuccess(signedIn: signedIn) == .uploadToCache, let uploadTranscript {
                Task.detached(priority: .utility) {
                    do { try await uploadTranscript(transcript, requestedLang) } catch {
                        Self.log.error("transcript upload failed: \(String(describing: error), privacy: .public)")
                    }
                }
            }
            return transcript
        } catch {
            Self.log.error("on-device transcript failed: \(String(describing: error), privacy: .public)")
            switch Self.afterDeviceFailure(error, signedIn: signedIn) {
            case .fail(let mapped): throw mapped
            case .tryServer(let orElse):
                do { return try await fetchTranscript(videoID, lang) } catch {
                    throw Self.finalError(device: orElse, server: error)
                }
            case .done, .uploadToCache: throw Self.deviceError(error)
            }
        }
    }

    /// The device's first preferred language as a bare code ("en-US" → "en"); the server
    /// falls back to what the video has.
    static func preferredLang(_ preferred: [String] = Locale.preferredLanguages) -> String? {
        guard let first = preferred.first, !first.isEmpty else { return nil }
        return Locale(identifier: first).language.languageCode?.identifier ?? first
    }

    static var live: YouTubeTranscriptLoader {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains(YouTubeTranscriptFixture.launchArgument) {
            return YouTubeTranscriptLoader(fetchTranscript: { id, _ in YouTubeTranscriptFixture.transcript(videoID: id) },
                                           fetchChannel: { _ in "Fixture Channel" })
        }
        #endif
        @Sendable func token() -> String? {
            SessionTokenStore(keychain: KeychainStore(service: IndieAccountConfiguration.fastTab.keychainService)).token()
        }
        let client = TranscriptClient(
            baseURL: TheIndieServerConfiguration.baseURL(configuration: .fastTab),
            gate: .allEnabled,
            authHeaders: {
                // No token: the server would answer 401, so don't make the call.
                guard let token = token() else { throw TranscriptError.notSignedIn }
                return ["Authorization": "Bearer \(token)"]
            }
        )
        let onDevice = YouTubeCaptionFetcher()
        return YouTubeTranscriptLoader(
            fetchTranscript: { try await client.transcript(videoId: $0, lang: $1) },
            fetchChannel: { await Self.oEmbedChannel(for: $0) },
            fetchOnDevice: { try await onDevice.transcript(videoId: $0, lang: $1) },
            uploadTranscript: { try await client.upload($0, requestedLang: $1) },
            isSignedIn: { token() != nil }
        )
    }

    /// YouTube's public oEmbed gives the channel name without an API key.
    private static func oEmbedChannel(for videoURL: URL) async -> String? {
        var components = URLComponents(string: "https://www.youtube.com/oembed")
        components?.queryItems = [URLQueryItem(name: "url", value: videoURL.absoluteString),
                                  URLQueryItem(name: "format", value: "json")]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        struct OEmbed: Decodable { let author_name: String? }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(OEmbed.self, from: data))?.author_name
    }
}
