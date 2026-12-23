import Foundation

func sineSamples(rate: Double, freq: Double, seconds: Double, amplitude: Float) -> [Float] {
    let count = Int(rate * seconds)
    var out = [Float](repeating: 0, count: count)
    for i in 0..<count {
        let t = Double(i) / rate
        out[i] = amplitude * Float(sin(2.0 * Double.pi * freq * t))
    }
    return out
}

func rms(_ samples: [Float]) -> Double {
    guard !samples.isEmpty else { return 0 }
    var sum = 0.0
    for s in samples { sum += Double(s) * Double(s) }
    return (sum / Double(samples.count)).squareRoot()
}

func signChanges(_ samples: [Float]) -> Int {
    var changes = 0
    var lastSign = 0
    for s in samples {
        let sign = s > 0 ? 1 : (s < 0 ? -1 : 0)
        if sign != 0 {
            if lastSign != 0 && sign != lastSign { changes += 1 }
            lastSign = sign
        }
    }
    return changes
}

func resampleChunked(_ input: [Float], inputRate: Double, chunk: Int) -> [Float] {
    var resampler = StreamingResampler(inputRate: inputRate, outputRate: 16000)
    var out: [Float] = []
    var index = 0
    while index < input.count {
        let end = min(input.count, index + chunk)
        out += resampler.process(Array(input[index..<end]))
        index = end
    }
    return out
}

enum ResampleTests {
    static var all: [TestCase] {
        [
            TestCase("Resample.downsample48kPreservesRmsAndZeroCrossRate") {
                let input = sineSamples(rate: 48000, freq: 440, seconds: 1.0, amplitude: 0.5)
                let output = resampleChunked(input, inputRate: 48000, chunk: 1024)
                expect(abs(output.count - 16000) <= 40, "output count ~16000, got \(output.count)")
                expectClose(rms(output), 0.5 / 2.0.squareRoot(), tolerance: 0.03, "RMS preserved")
                let halfPeriods = signChanges(output)
                expect(abs(halfPeriods - 2 * 440) <= 30, "zero crossings ~880, got \(halfPeriods)")
                expect(output.allSatisfy { abs($0) <= 0.55 }, "no overshoot beyond amplitude")
            },
            TestCase("Resample.chunkedMatchesWholeStream") {
                let input = sineSamples(rate: 44100, freq: 440, seconds: 1.0, amplitude: 0.4)
                var wholeResampler = StreamingResampler(inputRate: 44100, outputRate: 16000)
                let whole = wholeResampler.process(input)
                let chunked = resampleChunked(input, inputRate: 44100, chunk: 333)
                expect(abs(whole.count - chunked.count) <= 4, "counts close: \(whole.count) vs \(chunked.count)")
                expect(abs(rms(whole) - rms(chunked)) < 0.01, "rms close")
                expect(abs(signChanges(whole) - signChanges(chunked)) <= 6, "zero crossings close")
                expect(abs(whole.count - 16000) <= 60, "44100→16000 count ~16000, got \(whole.count)")
            },
            TestCase("Resample.identityAndUpsample") {
                var identity = StreamingResampler(inputRate: 16000, outputRate: 16000)
                let same = identity.process([0.1, 0.2, 0.3])
                expectEqual(same, [0.1, 0.2, 0.3])

                let input = sineSamples(rate: 8000, freq: 440, seconds: 1.0, amplitude: 0.5)
                var up = StreamingResampler(inputRate: 8000, outputRate: 16000)
                let output = up.process(input)
                expect(abs(output.count - 16000) <= 10, "upsampled count ~16000, got \(output.count)")
                expectClose(rms(output), 0.5 / 2.0.squareRoot(), tolerance: 0.03)
                expect(abs(signChanges(output) - 880) <= 30, "upsampled zero crossings ~880, got \(signChanges(output))")
            },
            TestCase("Pcm16.clampsAndScales") {
                let pcm = AudioMath.pcm16([0, 0.5, -0.5, 1.0, -1.0, 2.0, -2.0, 0.001])
                expectEqual(pcm[0], 0)
                expectEqual(pcm[1], 16384)
                expectEqual(pcm[2], -16384)
                expectEqual(pcm[3], 32767)
                expectEqual(pcm[4], -32767)
                expectEqual(pcm[5], 32767)
                expectEqual(pcm[6], -32767)
                expectEqual(pcm[7], 33)
            },
            TestCase("Pcm16.dbfsSilenceAndSine") {
                let silence = [Float](repeating: 0, count: 1024)
                expect(AudioMath.dbfs(samples: silence) <= -119, "silence is very low dBFS")
                let sine = sineSamples(rate: 16000, freq: 440, seconds: 0.5, amplitude: 0.5)
                let level = AudioMath.dbfs(samples: sine)
                // 0.5 amplitude sine RMS = 0.5/sqrt(2) → -9.03 dBFS
                expectClose(level, -9.03, tolerance: 0.2)
                expectEqual(AudioMath.dbfs(samples: []), -120)
            },
            TestCase("RecordingBuffer.capsAtMaxBytesAndFlagsOverflow") {
                let buffer = RecordingBuffer(sampleRate: 16000, maxBytes: 8)
                expectEqual(buffer.append([1, 2, 3]), false)
                expectEqual(buffer.count, 3)
                expectEqual(buffer.hasOverflowed, false)
                expectEqual(buffer.append([4, 5, 6]), true)
                expectEqual(buffer.count, 4)
                expectEqual(buffer.byteCount, 8)
                expectEqual(buffer.hasOverflowed, true)
                expectEqual(buffer.snapshot(), [1, 2, 3, 4])
                expectEqual(buffer.append([7, 8]), true)
                expectEqual(buffer.snapshot(), [1, 2, 3, 4])
                buffer.reset()
                expectEqual(buffer.count, 0)
                expectEqual(buffer.hasOverflowed, false)
                expectEqual(buffer.append([9]), false)
            },
            TestCase("RecordingBuffer.defaultLimitIs24MB") {
                let buffer = RecordingBuffer()
                expectEqual(buffer.maxBytes, 24 * 1024 * 1024)
                expectEqual(buffer.maxSamples, 12_582_912)
                // 60 s of 16 kHz PCM16 is 1.92 MB — well below the 24 MB hard cap.
                expect(96_000 * 2 < buffer.maxBytes)
            },
            TestCase("AudioTapState.resamplesAndReportsLevelAndLimit") {
                var levels: [Float] = []
                var limitCount = 0
                // 64 bytes = 32 samples at 16 kHz; 1024 frames @48k → ~341 output samples per chunk
                let state = AudioTapState(inputRate: 48000, maxBytes: 64, onLevel: { level in
                    levels.append(level)
                }, onLimitReached: {
                    limitCount += 1
                })
                Log.shared.clearRecentEvents()
                let chunk = sineSamples(rate: 48000, freq: 440, seconds: 1024.0 / 48000.0, amplitude: 0.5)
                for _ in 0..<2 { state.handle(samples: chunk) }
                try? await Task.sleep(nanoseconds: 80_000_000)
                expect(state.buffer.count <= 32, "buffer capped at 32 samples, got \(state.buffer.count)")
                expect(state.buffer.hasOverflowed, "overflow should be flagged")
                expect(!levels.isEmpty, "level callback should fire")
                if let last = levels.last {
                    expectClose(last, -9.03, tolerance: 0.6, "level dBFS of 0.5 sine")
                }
                expectEqual(limitCount, 1, "limit callback fires once")
                expect(Log.shared.recentEvents().contains { $0.name == "audio_buffer_limit_reached" }, "overflow logged")
            },
            TestCase("AudioCaptureFormat.prefersHardwareFormatOverClientDefault") {
                // AirPods Pro input: hardware is 24 kHz mono, while the HAL unit reports a
                // canonical 44.1 kHz stereo format on the client side. Using 44.1k/2 makes
                // AudioUnitRender fail, so the hardware format must win.
                let airpods = AudioCaptureFormat.resolve(
                    hardwareRate: 24000,
                    hardwareChannels: 1,
                    fallbackRate: 44100,
                    fallbackChannels: 2
                )
                expectEqual(airpods, AudioCaptureFormat(sampleRate: 24000, channelCount: 1))
                let builtIn = AudioCaptureFormat.resolve(
                    hardwareRate: 48000,
                    hardwareChannels: 2,
                    fallbackRate: nil,
                    fallbackChannels: 0
                )
                expectEqual(builtIn, AudioCaptureFormat(sampleRate: 48000, channelCount: 2))
                let fallback = AudioCaptureFormat.resolve(
                    hardwareRate: 0,
                    hardwareChannels: 0,
                    fallbackRate: 16000,
                    fallbackChannels: 3
                )
                expectEqual(fallback, AudioCaptureFormat(sampleRate: 16000, channelCount: 3))
                let clamped = AudioCaptureFormat.resolve(
                    hardwareRate: 48000,
                    hardwareChannels: 32,
                    fallbackRate: nil,
                    fallbackChannels: 0
                )
                expectEqual(clamped, AudioCaptureFormat(sampleRate: 48000, channelCount: 16))
                expectEqual(
                    AudioCaptureFormat.resolve(hardwareRate: .nan, hardwareChannels: 0, fallbackRate: nil, fallbackChannels: 0),
                    nil
                )
                expectEqual(
                    AudioCaptureFormat.resolve(hardwareRate: 48000, hardwareChannels: 0, fallbackRate: nil, fallbackChannels: 0),
                    nil
                )
            },
        ]
    }
}
