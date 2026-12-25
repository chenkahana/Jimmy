import Foundation

nonisolated extension DownloadFailure {
    init(error: any Error) {
        let error = error as NSError
        let causes = [error] + error.underlyingErrors.map { $0 as NSError }
        let nested = causes.dropFirst().flatMap(\.underlyingErrors).map { $0 as NSError }
        if (causes + nested).contains(where: Self.isOutOfSpace) {
            self = .noSpace
            return
        }
        guard error.domain == NSURLErrorDomain else {
            self = .other
            return
        }
        self = switch error.code {
        // URLSession's own code for a full disk; the underlying error isn't always attached.
        case NSURLErrorCannotWriteToFile:
            .noSpace
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed,
             NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive:
            .offline
        case NSURLErrorBadURL, NSURLErrorUnsupportedURL, NSURLErrorResourceUnavailable, NSURLErrorFileDoesNotExist:
            .notAvailable
        default:
            .other
        }
    }

    /// The failure an HTTP status stands for, or `nil` when the response body is the file.
    init?(httpStatus: Int) {
        switch httpStatus {
        case 200..<300: return nil
        // Timed out and rate limited: the file is there, just not now.
        case 408, 429: self = .other
        case 400..<500: self = .notAvailable
        default: self = .other
        }
    }

    private static func isOutOfSpace(_ error: NSError) -> Bool {
        switch error.domain {
        case NSPOSIXErrorDomain: [ENOSPC, EDQUOT].contains(Int32(error.code))
        case NSCocoaErrorDomain: error.code == NSFileWriteOutOfSpaceError
        default: false
        }
    }
}
