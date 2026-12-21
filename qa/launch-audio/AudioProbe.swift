import AVFoundation
import Foundation
import UIKit

@main
final class AudioProbe: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        let label = UILabel()
        label.text = "Offline background audio fixture"
        label.textColor = .label
        label.sizeToFit()
        label.center = CGPoint(x: 190, y: 190)
        controller.view.addSubview(label)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window

        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.recordInterruption() }
        }

        do {
            guard let audio = Bundle.main.url(forResource: "tone", withExtension: "wav") else { return true }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            let player = try AVAudioPlayer(contentsOf: audio)
            self.player = player
            if !player.play() { write(["error": "player did not start"], as: "error.json") }
            tick()
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } catch {
            write(["error": String(describing: error)], as: "error.json")
        }
        return true
    }

    private func tick() {
        guard let player else { return }
        write(["time": player.currentTime, "playing": player.isPlaying,
               "at": Date().timeIntervalSince1970], as: "sample.json")
    }

    private func recordInterruption() {
        write(["began": true, "time": player?.currentTime ?? 0,
               "at": Date().timeIntervalSince1970], as: "interruption.json")
    }

    private func write(_ values: [String: Any], as file: String) {
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return }
        try? data.write(to: url.appendingPathComponent(file), options: .atomic)
    }
}
