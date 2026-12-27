#if os(iOS)
import AVFoundation

/// Wraps AVAudioSession: categories, permission, interruptions and route changes.
public final class AudioSession {
    public enum Event { case interruptionBegan, interruptionEnded(shouldResume: Bool), outputLost, configurationChanged, servicesReset }

    public var onEvent: ((Event) -> Void)?
    private var tokens: [NSObjectProtocol] = []
    private let session = AVAudioSession.sharedInstance()

    public init() {
        let nc = NotificationCenter.default
        tokens.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] n in
            guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began { self?.onEvent?(.interruptionBegan); return }
            let options = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            self?.onEvent?(.interruptionEnded(shouldResume: options.contains(.shouldResume)))
        })
        tokens.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] n in
            guard let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt, let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            if reason == .oldDeviceUnavailable { self?.onEvent?(.outputLost) }
        })
        tokens.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            self?.onEvent?(.configurationChanged)
        })
        tokens.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            self?.onEvent?(.servicesReset)
        })
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

    public func activateForPlayback() throws {
        if session.category != .playback { try session.setCategory(.playback, mode: .default) }
        try session.setActive(true)
    }

    public func activateForRecording() throws {
        // Measurement mode avoids the system's voice processing; Mawja does its own.
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setPreferredSampleRate(48_000)
        try session.setActive(true)
    }

    public func deactivate() { try? session.setActive(false, options: .notifyOthersOnDeactivation) }

    public var outputLatency: Double { session.outputLatency }
    public var roundTripLatency: Double { session.outputLatency + session.inputLatency }

    /// Monitoring other tracks while recording only makes sense when the microphone cannot hear them.
    public var hasHeadphones: Bool {
        session.currentRoute.outputs.contains { [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .usbAudio].contains($0.portType) }
    }

    public static func requestMicrophone() async -> Bool {
        await withCheckedContinuation { c in
            if #available(iOS 17, *) {
                AVAudioApplication.requestRecordPermission { c.resume(returning: $0) }
            } else {
                AVAudioSession.sharedInstance().requestRecordPermission { c.resume(returning: $0) }
            }
        }
    }
}
#endif
