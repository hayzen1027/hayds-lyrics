import AVFoundation
import Foundation
import UIKit

/// Maintains a sub-audible `.mixWithOthers` audio playback stream so iOS does not suspend
/// live lyric synchronization when exiting the app, locking the phone, or switching CarPlay focus.
/// Never ducks or interrupts Spotify / CarPlay audio.
@MainActor
final class BackgroundKeepAlive {
    private var audioPlayer: AVAudioPlayer?
    private var isDesiredActive: Bool = false
    private var isSessionActive: Bool = false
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
                    self.isSessionActive = false
                    if self.audioPlayer?.isPlaying != true {
                        self.forceActivateAndPlay()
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
                    self.audioPlayer = nil
                    self.isSessionActive = false
                    if self.isDesiredActive {
                        self.forceActivateAndPlay()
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
                    guard let self, self.isDesiredActive else { return }
                    self.forceActivateAndPlay()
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
        if !isSessionActive || audioPlayer == nil || audioPlayer?.isPlaying != true {
            forceActivateAndPlay()
        }
    }

    func ensurePlaying() {
        guard isDesiredActive, audioPlayer?.isPlaying != true else { return }
        forceActivateAndPlay()
    }

    func forceActivateAndPlay() {
        isDesiredActive = true

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            isSessionActive = true
        } catch {
            isSessionActive = false
            return
        }

        if audioPlayer == nil {
            let wavData = Self.makeSubAudibleKeepAliveWavData(durationSeconds: 4, sampleRate: 16_000)
            guard let player = try? AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue) else {
                return
            }
            player.numberOfLoops = -1
            player.volume = 0.02
            player.prepareToPlay()
            audioPlayer = player
        }

        if audioPlayer?.isPlaying != true {
            audioPlayer?.play()
        }
    }

    func stop() {
        isDesiredActive = false
        isSessionActive = false
        audioPlayer?.stop()
        audioPlayer = nil
        endBackgroundTaskIfNeeded()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard isDesiredActive,
              let typeRaw,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }

        isSessionActive = false

        switch type {
        case .began:
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                self?.ensurePlaying()
            }
        case .ended:
            let _ = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            forceActivateAndPlay()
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

        forceActivateAndPlay()

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self else { return }
            if self.isDesiredActive {
                self.forceActivateAndPlay()
            }
            try? await Task.sleep(for: .milliseconds(1400))
            if self.isDesiredActive {
                self.forceActivateAndPlay()
            }
            self.endBackgroundTaskIfNeeded()
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard bgTaskID != .invalid else { return }
        let id = bgTaskID
        bgTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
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

        for idx in 0..<sampleCount {
            let sample: Int16 = (idx & 1 == 0) ? 2 : -2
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
