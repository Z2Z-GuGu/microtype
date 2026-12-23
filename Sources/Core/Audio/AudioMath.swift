import Foundation

enum AudioMath {
    /// RMS level in dBFS for float samples in -1...1. Digital silence maps to -120 dBFS.
    static func dbfs(samples: [Float]) -> Float {
        guard !samples.isEmpty else { return -120 }
        var sum: Double = 0
        for sample in samples {
            let value = Double(sample)
            sum += value * value
        }
        let rms = (sum / Double(samples.count)).squareRoot()
        if rms <= 1e-7 { return -120 }
        return Float(20.0 * log10(rms))
    }

    /// True when at least one 20 ms frame of PCM16 audio reaches `thresholdDb` RMS.
    /// Used to avoid uploading pure silence to the ASR service, where Whisper-like models
    /// tend to hallucinate repeated filler words (e.g. "没有没有没有没有").
    static func hasSpeech(
        pcm: [Int16],
        sampleRate: Double = RecordingBuffer.targetSampleRate,
        thresholdDb: Float = -45,
        frameMs: Double = 20
    ) -> Bool {
        guard !pcm.isEmpty else { return false }
        let frameSize = max(1, Int(sampleRate * frameMs / 1000.0))
        var index = 0
        while index < pcm.count {
            let end = min(pcm.count, index + frameSize)
            var sum = 0.0
            for i in index..<end {
                let value = Double(pcm[i]) / 32768.0
                sum += value * value
            }
            let rms = (sum / Double(end - index)).squareRoot()
            let db: Float = rms <= 1e-7 ? -120 : Float(20.0 * log10(rms))
            if db >= thresholdDb { return true }
            index = end
        }
        return false
    }

    /// Clamp to [-1, 1] and scale to signed 16-bit PCM.
    static func pcm16(_ samples: [Float]) -> [Int16] {
        var out = [Int16]()
        out.reserveCapacity(samples.count)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let scaled = (Double(clamped) * 32767.0).rounded()
            out.append(Int16(max(-32768.0, min(32767.0, scaled))))
        }
        return out
    }
}

/// Streaming mono resampler to 16 kHz with a box pre-filter when downsampling.
struct StreamingResampler: Sendable {
    let inputRate: Double
    let outputRate: Double
    private var buffer: [Float] = []
    private var phase: Double = 0

    init(inputRate: Double, outputRate: Double = 16000) {
        self.inputRate = inputRate > 0 ? inputRate : 48000
        self.outputRate = outputRate
    }

    mutating func reset() {
        buffer.removeAll()
        phase = 0
    }

    mutating func process(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        if abs(inputRate - outputRate) < 0.5 {
            return samples
        }
        buffer.append(contentsOf: samples)
        let step = inputRate / outputRate
        var output: [Float] = []
        if step >= 1 {
            // Downsampling: average input samples inside [pos - step/2, pos + step/2].
            while true {
                let pos = phase
                let upper = pos + step / 2
                let lower = pos - step / 2
                let neededIndex = Int(ceil(upper))
                if neededIndex > buffer.count - 1 { break }
                let start = max(0, Int(ceil(lower)))
                let end = min(buffer.count - 1, Int(floor(upper)))
                if start <= end {
                    var sum: Float = 0
                    for index in start...end { sum += buffer[index] }
                    output.append(sum / Float(end - start + 1))
                } else {
                    output.append(linearSample(at: pos))
                }
                phase += step
            }
        } else {
            // Upsampling: linear interpolation.
            while true {
                let pos = phase
                let neededIndex = Int(ceil(pos))
                if neededIndex > buffer.count - 1 { break }
                output.append(linearSample(at: pos))
                phase += step
            }
        }
        // Keep one sample before the window start for continuity across chunks.
        let drop = Int(floor(phase - step / 2)) - 1
        if drop > 0 && drop <= buffer.count {
            buffer.removeFirst(drop)
            phase -= Double(drop)
        }
        return output
    }

    private func linearSample(at position: Double) -> Float {
        let i0 = max(0, min(buffer.count - 1, Int(floor(position))))
        let frac = Float(position - Double(i0))
        let i1 = min(buffer.count - 1, i0 + 1)
        return buffer[i0] * (1 - frac) + buffer[i1] * frac
    }
}

/// Thread-safe bounded PCM16 accumulator. Never persists to disk.
final class RecordingBuffer: @unchecked Sendable {
    static let defaultMaxBytes = 24 * 1024 * 1024
    static let targetSampleRate: Double = 16000

    let sampleRate: Double
    let maxBytes: Int
    private let lock = NSLock()
    private var storage: [Int16] = []
    private var overflowed = false

    init(sampleRate: Double = 16000, maxBytes: Int = RecordingBuffer.defaultMaxBytes) {
        self.sampleRate = sampleRate
        self.maxBytes = max(0, maxBytes)
    }

    var maxSamples: Int { maxBytes / 2 }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return storage.count
    }

    var byteCount: Int { count * 2 }

    var hasOverflowed: Bool {
        lock.lock(); defer { lock.unlock() }
        return overflowed
    }

    /// Appends samples, truncating at `maxSamples`. Returns true when this call overflowed
    /// (either now or previously). Triggers the log event once per overflow.
    @discardableResult
    func append(_ samples: [Int16]) -> Bool {
        lock.lock()
        let cap = maxSamples
        var didOverflowNow = false
        if storage.count + samples.count > cap {
            let room = max(0, cap - storage.count)
            if room > 0 { storage.append(contentsOf: samples.prefix(room)) }
            didOverflowNow = true
            overflowed = true
            lock.unlock()
            if didOverflowNow {
                Log.shared.event(.warn, .audio, "audio_buffer_limit_reached", fields: [
                    ("bytes", String(cap * 2)),
                ])
            }
            return true
        }
        storage.append(contentsOf: samples)
        let alreadyOverflowed = overflowed
        lock.unlock()
        return didOverflowNow || alreadyOverflowed
    }

    func snapshot() -> [Int16] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    func reset() {
        lock.lock()
        storage.removeAll(keepingCapacity: false)
        overflowed = false
        lock.unlock()
    }
}
