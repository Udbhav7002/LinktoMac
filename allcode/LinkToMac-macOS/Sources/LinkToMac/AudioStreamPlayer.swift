import AVFoundation
import Combine
import Foundation

/// Safe, bounded-latency playback for incoming 16 kHz mono signed 16-bit
/// little-endian PCM audio frames (live Android microphone stream).
@MainActor
final class AudioStreamPlayer: ObservableObject {
    static let shared = AudioStreamPlayer()

    @Published var isPlaying: Bool = false
    /// Smoothed RMS amplitude in `0...1` for the live microphone level meter.
    @Published var level: Float = 0
    @Published var isMuted: Bool = false {
        didSet {
            guard oldValue != isMuted else { return }
            if audioConfigured {
                playerNode.volume = isMuted ? 0 : 1
                if isMuted {
                    // Drop any queued audio so unmuting resumes live instead of
                    // playing stale buffered frames.
                    generation &+= 1
                    playerNode.stop()
                    pendingBuffers = 0
                }
            }
        }
    }

    private static let sampleRate: Double = 16000
    private static let maxPendingBuffers = 8
    private static let maxFrameBytes = 65_536

    private let format: AVAudioFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: AudioStreamPlayer.sampleRate,
        channels: 1,
        interleaved: false
    )!
    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var audioConfigured = false
    private var pendingBuffers = 0
    private var generation: UInt64 = 0
    private var configObserver: NSObjectProtocol?

    private init() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.generation &+= 1
                self.pendingBuffers = 0
                if self.audioConfigured {
                    self.playerNode.stop()
                }
            }
        }
    }

    func playPCMFrame(_ data: Data) {
        guard data.count <= Self.maxFrameBytes else { return }
        let sampleCount = data.count / 2 // Safely drops an odd trailing byte.
        guard sampleCount > 0 else { return }

        // If muted or already at the buffer cap, still meter the live signal
        // without allocating or queuing extra audio buffers (keeps latency flat).
        guard !isMuted, pendingBuffers < Self.maxPendingBuffers else {
            let rms = computeRMS(from: data, sampleCount: sampleCount)
            updateSmoothedLevel(rms)
            if isMuted && !isPlaying {
                isPlaying = true
            }
            return
        }

        configureEngineIfNeeded()

        if !audioEngine.isRunning {
            do {
                try audioEngine.start()
            } catch {
                print("[LinkToMac] Audio engine failed to start: \(error.localizedDescription)")
                if isPlaying { isPlaying = false }
                return
            }
        }

        if !playerNode.isPlaying {
            playerNode.play()
        }
        if !isPlaying {
            isPlaying = true
        }

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(sampleCount)
        ), let floatChannel = buffer.floatChannelData?[0] else {
            return
        }

        buffer.frameLength = AVAudioFrameCount(sampleCount)
        var sumSquares: Float = 0
        data.withUnsafeBytes { rawBuf in
            for i in 0..<sampleCount {
                let raw = rawBuf.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                let sample = Float(Int16(littleEndian: raw)) / 32768.0
                floatChannel[i] = sample
                sumSquares += sample * sample
            }
        }

        let rms = sqrt(sumSquares / Float(sampleCount))
        updateSmoothedLevel(rms)

        let currentGeneration = generation
        pendingBuffers += 1
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.pendingBuffers = max(0, self.pendingBuffers - 1)
            }
        }
    }

    func stop() {
        generation &+= 1
        if audioConfigured {
            playerNode.stop()
            audioEngine.stop()
        }
        pendingBuffers = 0
        if isPlaying { isPlaying = false }
        if level != 0 { level = 0 }
    }

    private func configureEngineIfNeeded() {
        guard !audioConfigured else { return }
        audioEngine.attach(playerNode)
        audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
        playerNode.volume = isMuted ? 0 : 1
        audioConfigured = true
    }

    private func computeRMS(from data: Data, sampleCount: Int) -> Float {
        var sumSquares: Float = 0
        data.withUnsafeBytes { rawBuf in
            for i in 0..<sampleCount {
                let raw = rawBuf.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                let sample = Float(Int16(littleEndian: raw)) / 32768.0
                sumSquares += sample * sample
            }
        }
        return sqrt(sumSquares / Float(sampleCount))
    }

    private func updateSmoothedLevel(_ rms: Float) {
        let clampedRMS = min(1.0, max(0.0, rms))
        let alpha: Float = clampedRMS > level ? 0.5 : 0.2
        let smoothed = min(1.0, max(0.0, level * (1.0 - alpha) + clampedRMS * alpha))
        // Avoid redundant @Published updates on near-identical frames.
        if abs(smoothed - level) > 0.002 || (smoothed == 0 && level != 0) {
            level = smoothed
        }
    }
}
