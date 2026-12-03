import AVFoundation
import CoreMedia
import Foundation
import UIKit

/// Maintains a sub-audible 48 kHz infrasonic `AVQueuePlayer` + `AVPlayerLooper` stream with `.mixWithOthers`
/// so iOS does not suspend lyric synchronization when exiting the app, locking the phone, or using CarPlay,
/// and drives background lyric ticks via CoreMedia's hardware audio `CMTimebase`.
/// Never ducks or interrupts Spotify / CarPlay audio.
@MainActor
final class BackgroundKeepAlive {
    var onAudioTick: (() -> Void)?
    private(set) var lastAudioError: String?

    var isCurrentlyPlaying: Bool { (queuePlayer?.rate ?? 0) > 0 }
    var currentRate: Float { queuePlayer?.rate ?? 0 }

    private var queuePlayer: AVQueuePlayer?
    private var playerLooper: AVPlayerLooper?
    private var timeObserverToken: Any?
    private var isDesiredActive: Bool = false
    private var isSessionConfigured: Bool = false
    private var bgTaskID: UIBackgroundTaskIdentifier = .invalid
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        observers.append(
            nc.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session,
                queue: .main
            ) { [weak self] notification in
                let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
                Task { @MainActor [weak self] in
                    self?.handleInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
                }
            }
        )

        observers.append(
            nc.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: session,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isDesiredActive else { return }
                    if (self.queuePlayer?.rate ?? 0) == 0 {
                        self.isSessionConfigured = false
                        self.activateSessionAndPlay()
                    }
                }
            }
        )

        observers.append(
            nc.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.tearDownPlayer()
                    self.isSessionConfigured = false
                    if self.isDesiredActive {
                        self.activateSessionAndPlay()
                    }
                }
            }
        )

        observers.append(
            nc.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.ensurePlaying()
                }
            }
        )

        observers.append(
            nc.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleDidEnterBackground()
                }
            }
        )
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func startIfNeeded() {
        isDesiredActive = true
        ensurePlaying()
    }

    func ensurePlaying() {
        guard isDesiredActive else { return }
        if isSessionConfigured, let player = queuePlayer, player.rate > 0 {
            return
        }
        activateSessionAndPlay()
    }

    func activateSessionAndPlay() {
        isDesiredActive = true

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            isSessionConfigured = true
            lastAudioError = nil
        } catch {
            isSessionConfigured = false
            lastAudioError = error.localizedDescription
            return
        }

        if queuePlayer == nil {
            let url = Self.makeOrLoadKeepAliveWavURL()
            let templateItem = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.automaticallyWaitsToMinimizeStalling = false
            player.volume = 0.05

            let looper = AVPlayerLooper(player: player, templateItem: templateItem)
            let interval = CMTime(seconds: 0.20, preferredTimescale: 600)
            let token = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onAudioTick?()
                }
            }

            self.queuePlayer = player
            self.playerLooper = looper
            self.timeObserverToken = token
        }

        if (queuePlayer?.rate ?? 0) == 0 {
            queuePlayer?.play()
        }
    }

    func stop() {
        isDesiredActive = false
        isSessionConfigured = false
        tearDownPlayer()
        endBackgroundTaskIfNeeded()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func tearDownPlayer() {
        if let token = timeObserverToken, let player = queuePlayer {
            player.removeTimeObserver(token)
        }
        timeObserverToken = nil
        playerLooper?.disableLooping()
        playerLooper = nil
        queuePlayer?.pause()
        queuePlayer?.removeAllItems()
        queuePlayer = nil
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard isDesiredActive,
              let typeRaw,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }

        isSessionConfigured = false

        switch type {
        case .began:
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                self?.ensurePlaying()
            }
        case .ended:
            let _ = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            activateSessionAndPlay()
        @unknown default:
            break
        }
    }

    private func handleDidEnterBackground() {
        guard isDesiredActive else { return }

        endBackgroundTaskIfNeeded()
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "LyricsAudioKeepAliveHandoff") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endBackgroundTaskIfNeeded()
            }
        }

        ensurePlaying()

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            self.ensurePlaying()
            try? await Task.sleep(for: .milliseconds(1000))
            self.ensurePlaying()
            self.endBackgroundTaskIfNeeded()
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard bgTaskID != .invalid else { return }
        let id = bgTaskID
        bgTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    private static func makeOrLoadKeepAliveWavURL() -> URL {
        let durationSeconds = 4
        let sampleRate = 48_000
        let expectedSize = 44 + (durationSeconds * sampleRate * 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("keepalive_48k.wav")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int,
           size == expectedSize {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.none], ofItemAtPath: url.path)
            return url
        }

        let wavData = makeSubAudibleKeepAliveWavData(durationSeconds: durationSeconds, sampleRate: sampleRate)
        try? wavData.write(to: url, options: [.atomic, .noFileProtection])
        return url
    }

    private static func makeSubAudibleKeepAliveWavData(durationSeconds: Int, sampleRate: Int) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let sampleCount = max(1, durationSeconds * sampleRate)
        let byteRate = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(sampleCount * Int(blockAlign))
        let riffChunkSize = 36 + dataSize

        var data = Data(capacity: Int(44 + dataSize))
        data.append(contentsOf: "RIFF".utf8)
        data.appendLittleEndian(riffChunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        data.appendLittleEndian(UInt32(16)) // PCM subchunk size
        data.appendLittleEndian(UInt16(1))  // PCM audio format
        data.appendLittleEndian(numChannels)
        data.appendLittleEndian(UInt32(sampleRate))
        data.appendLittleEndian(byteRate)
        data.appendLittleEndian(blockAlign)
        data.appendLittleEndian(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        data.appendLittleEndian(dataSize)

        let omega = 2.0 * Double.pi * 20.0 / Double(sampleRate)
        for idx in 0..<sampleCount {
            let sample = Int16((sin(omega * Double(idx)) * 450.0).rounded())
            data.appendLittleEndian(sample)
        }
        return data
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { bytes in
            append(contentsOf: bytes)
        }
    }
}
