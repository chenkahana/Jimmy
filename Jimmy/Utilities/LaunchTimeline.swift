#if DEBUG
import Foundation
import UIKit

/// Prints how long a launch took, from when iOS started the process, for `Tools/bench`.
@MainActor
enum LaunchTimeline {
    private static let isOn = ProcessInfo.processInfo.environment["JIMMY_LAUNCH_TIMELINE"] == "1"
    private static var watcher: Watcher?

    static func mark(_ name: String) {
        guard isOn, let started = processStart else { return }
        print(String(format: "JIMMY_LAUNCH %@ %.1f", name, Date.now.timeIntervalSince(started) * 1_000))
        fflush(stdout)
    }

    /// The Queue has its rows. They are on screen with the next frame, and the app answers to touches once ten
    /// frames in a row come on time.
    static func contentAppeared() {
        guard isOn, watcher == nil else { return }
        watcher = Watcher()
    }

    private static var processStart: Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1e6)
    }

    private final class Watcher: NSObject {
        private var link: CADisplayLink?
        private var last: CFTimeInterval?
        private var steady = 0
        private var steadySince = Date.now

        override init() {
            super.init()
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }

        @objc private func tick() {
            let now = CACurrentMediaTime()
            defer { last = now }
            guard let last else { return LaunchTimeline.mark("content") }
            if now - last > 0.025 { steady = 0 }
            if steady == 0 { steadySince = .now }
            steady += 1
            guard steady == 10, let started = LaunchTimeline.processStart else { return }
            print(String(format: "JIMMY_LAUNCH interactive %.1f", steadySince.timeIntervalSince(started) * 1_000))
            fflush(stdout)
            link?.invalidate()
        }
    }
}
#endif
