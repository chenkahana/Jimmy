import Foundation

/// Cold-start timing for CI (design repo, perceived speed). With `JIMMY_COLD_START_PROBE=<file>` set, each mark appends
/// "<name> <milliseconds since the process started>" to that file. Without it, every call is a no-op.
enum ColdStartProbe {
    private static let path = ProcessInfo.processInfo.environment["JIMMY_COLD_START_PROBE"]

    static func mark(_ name: String) {
        guard let path, !path.isEmpty else { return }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return }
        let start = info.kp_proc.p_un.__p_starttime
        let startSeconds = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        let milliseconds = Int((Date().timeIntervalSince1970 - startSeconds) * 1000)
        let line = "\(name) \(milliseconds)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
