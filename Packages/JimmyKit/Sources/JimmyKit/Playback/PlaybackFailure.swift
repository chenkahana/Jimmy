import AVFoundation
import Foundation

/// Why the loaded episode couldn't play, for the message that explains it.
public nonisolated struct PlaybackFailure: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// This device has no internet connection.
        case offline
        /// The server refused the audio or no longer has it, or the episode has none.
        case notAvailable
        case other
    }

    public let episodeID: UUID
    public let reason: Reason

    public init(episodeID: UUID, reason: Reason) {
        self.episodeID = episodeID
        self.reason = reason
    }
}

public nonisolated extension PlaybackFailure.Reason {
    /// `AVError.mediaServicesWereReset`, which the macOS SDK, where this package's tests run, lacks.
    private static let mediaServicesWereReset = -11819

    /// `nil` for a media services reset, which `Playback` recovers from without a message.
    ///
    /// AVPlayer turns an HTTP status into an `NSURLError`: 404 is `fileDoesNotExist`, 403
    /// `noPermissionsToReadFile`, 401 `userAuthenticationRequired`, and 410 and 5xx both
    /// `resourceUnavailable`. A lost connection or an unknown host stays `other`, since the server
    /// can cause those too.
    init?(error: (any Error)?) {
        var current = error.map { $0 as NSError }
        while let error = current {
            switch (error.domain, error.code) {
            case (AVFoundationErrorDomain, Self.mediaServicesWereReset):
                return nil
            case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet),
                 (NSURLErrorDomain, NSURLErrorDataNotAllowed),
                 (NSURLErrorDomain, NSURLErrorInternationalRoamingOff):
                self = .offline
                return
            case (NSURLErrorDomain, NSURLErrorFileDoesNotExist),
                 (NSURLErrorDomain, NSURLErrorNoPermissionsToReadFile),
                 (NSURLErrorDomain, NSURLErrorUserAuthenticationRequired),
                 (NSURLErrorDomain, NSURLErrorResourceUnavailable),
                 (NSURLErrorDomain, NSURLErrorAppTransportSecurityRequiresSecureConnection):
                self = .notAvailable
                return
            default:
                current = error.userInfo[NSUnderlyingErrorKey] as? NSError
            }
        }
        self = .other
    }
}
