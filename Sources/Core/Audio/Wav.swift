import Foundation

enum WavBuilder {
    /// 44-byte canonical WAV header + PCM16 little-endian samples: PCM(1) / mono / 16-bit.
    static func build(pcm: [Int16], sampleRate: UInt32 = 16000) -> Data {
        let dataSize = UInt32(pcm.count * 2)
        var data = Data(capacity: 44 + Int(dataSize))
        appendASCII("RIFF", to: &data)
        appendUInt32(36 + dataSize, to: &data)
        appendASCII("WAVE", to: &data)
        appendASCII("fmt ", to: &data)
        appendUInt32(16, to: &data)
        appendUInt16(1, to: &data)              // PCM
        appendUInt16(1, to: &data)              // mono
        appendUInt32(sampleRate, to: &data)
        appendUInt32(sampleRate * 2, to: &data) // byte rate
        appendUInt16(2, to: &data)              // block align
        appendUInt16(16, to: &data)             // bits per sample
        appendASCII("data", to: &data)
        appendUInt32(dataSize, to: &data)
        for sample in pcm {
            appendUInt16(UInt16(bitPattern: sample), to: &data)
        }
        return data
    }

    private static func appendASCII(_ string: String, to data: inout Data) {
        data.append(contentsOf: Array(string.utf8))
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
