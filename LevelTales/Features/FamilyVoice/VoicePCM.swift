import Foundation

/// Reads the bounded WAV prefix returned by the private audio endpoint. No audio is written to disk.
struct VoicePCM {
    let sampleRate: Int
    let start: Int
    let byteCount: Int
    var bytesPerSecond: Int { sampleRate * 2 }

    init(prefix: Data, maxDuration: Int? = 600) throws {
        let bytes = [UInt8](prefix)
        func tag(_ index: Int) -> String { String(decoding: bytes[index..<(index + 4)], as: UTF8.self) }
        func uint16(_ i: Int) -> Int { Int(bytes[i]) | (Int(bytes[i + 1]) << 8) }
        func uint32(_ i: Int) -> Int { uint16(i) | (uint16(i + 2) << 16) }
        let invalid = VoiceFailure("此音轨不是受支持的单声道 PCM WAV。")
        guard bytes.count >= 44, tag(0) == "RIFF", tag(8) == "WAVE" else { throw invalid }
        let fileLength = uint32(4) + 8
        var rate: Int?
        var offset = 12
        while offset + 8 <= bytes.count {
            let size = uint32(offset + 4)
            let payload = offset + 8
            guard payload + size <= fileLength else { throw invalid }
            switch tag(offset) {
            case "fmt ":
                guard size >= 16, payload + 16 <= bytes.count, uint16(payload) == 1,
                      uint16(payload + 2) == 1, uint16(payload + 14) == 16,
                      uint16(payload + 12) == 2 else { throw invalid }
                let hz = uint32(payload + 4)
                guard (16_000...48_000).contains(hz), uint32(payload + 8) == hz * 2 else { throw invalid }
                rate = hz
            case "data":
                guard let rate, size > 0, size.isMultiple(of: 2), maxDuration.map({ size <= rate * 2 * $0 }) ?? true else { throw invalid }
                sampleRate = rate
                start = payload
                byteCount = size
                return
            default: break
            }
            offset = payload + size + size % 2
        }
        throw invalid
    }

    func wav(containing pcm: Data) -> Data {
        var data = Data()
        func text(_ s: String) { data.append(contentsOf: s.utf8) }
        func number(_ n: Int, _ bytes: Int) {
            for i in 0..<bytes { data.append(UInt8(truncatingIfNeeded: n >> (8 * i))) }
        }
        text("RIFF"); number(36 + pcm.count, 4); text("WAVEfmt "); number(16, 4)
        number(1, 2); number(1, 2); number(sampleRate, 4); number(bytesPerSecond, 4)
        number(2, 2); number(16, 2); text("data"); number(pcm.count, 4); data.append(pcm)
        return data
    }
}
