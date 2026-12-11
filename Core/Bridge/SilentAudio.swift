import Foundation

enum SilentAudio {
    static func makeWav() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xq-silence.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let sampleRate: UInt32 = 8000
        let seconds: UInt32 = 1
        let dataSize = sampleRate * seconds * 2

        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8))
        data.append(u32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.append(u32(16))
        data.append(u16(1))
        data.append(u16(1))
        data.append(u32(sampleRate))
        data.append(u32(sampleRate * 2))
        data.append(u16(2))
        data.append(u16(16))
        data.append(contentsOf: Array("data".utf8))
        data.append(u32(dataSize))
        data.append(Data(count: Int(dataSize)))

        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    private static func u32(_ value: UInt32) -> Data {
        var v = value.littleEndian
        return Data(bytes: &v, count: 4)
    }

    private static func u16(_ value: UInt16) -> Data {
        var v = value.littleEndian
        return Data(bytes: &v, count: 2)
    }
}
