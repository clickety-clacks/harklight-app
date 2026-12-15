import Foundation
import QuartzCore

/// Included only in the opt-in performance App target.
@MainActor
final class MainThreadDisplayProbe: NSObject {
    private struct Sample: Encodable, Sendable {
        let callback: Double
        let frame: Double
        let deadline: Double
    }

    private struct Window: Encodable, Sendable {
        let started: Double
        let ended: Double
        let calibrationDelay: Double?
        let calibrationStarted: Double?
        let samples: [Sample]
    }

    private static var instance: MainThreadDisplayProbe?
    private let channel: String
    private let calibration: Bool
    private var link: CADisplayLink?
    private var tokens: [Int32] = []
    private var started: Double?
    private var calibrationStarted: Double?
    private var samples: [Sample] = []

    static func install() {
        let env = ProcessInfo.processInfo.environment
        guard let channel = env["HARKLIGHT_PERF_DISPLAY_CHANNEL"] else { return }
        let mode = env["HARKLIGHT_PERF_DISPLAY_MODE"]
        let probe = MainThreadDisplayProbe(channel: channel, calibration: mode == "calibration")
        instance = probe
        if mode == "launch" || mode == "calibration" {
            probe.begin()
        }
    }

    private init(channel: String, calibration: Bool) {
        self.channel = channel
        self.calibration = calibration
        super.init()
        observe("begin") { $0.begin(); notify_post($0.channel + ".began") }
        observe("end") { $0.end() }
    }

    private func observe(_ event: String, receive: @escaping @MainActor @Sendable (MainThreadDisplayProbe) -> Void) {
        var token: Int32 = 0
        let result = notify_register_dispatch(channel + "." + event, &token, .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { receive(self) }
            }
        }
        if result == UInt32(NOTIFY_STATUS_OK) { tokens.append(token) }
    }

    private func begin() {
        guard started == nil else { return }
        started = CACurrentMediaTime()
        let displayLink = CADisplayLink(target: self, selector: #selector(frame(_:)))
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
    }

    @objc private func frame(_ displayLink: CADisplayLink) {
        samples.append(Sample(callback: CACurrentMediaTime(), frame: displayLink.timestamp,
                              deadline: displayLink.targetTimestamp))
        if calibration, samples.count == 3 {
            // A known delay in the disposable calibration app, never in journeys.
            calibrationStarted = CACurrentMediaTime()
            Thread.sleep(forTimeInterval: 0.12)
        }
        if calibration, samples.count == 8 {
            end()
        }
    }

    private func end() {
        guard let started else { return }
        link?.invalidate()
        link = nil
        self.started = nil
        let window = Window(started: started, ended: CACurrentMediaTime(),
                            calibrationDelay: calibration ? 0.12 : nil,
                            calibrationStarted: calibrationStarted, samples: samples)
        samples = []
        let done = channel + ".ended"
        Task.detached {
            defer { notify_post(done) }
            do {
                let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
                let output = caches.appendingPathComponent("HarklightPerformance", isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                let path = output.appendingPathComponent(UUID().uuidString + ".json")
                try JSONEncoder().encode(window).write(to: path, options: .atomic)
            } catch {
                // The host treats missing raw display evidence as unavailable.
            }
        }
    }
}
