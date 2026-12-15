import Foundation

private func wav(_ data: Data, codec: UInt16 = 3, bits: UInt16 = 32, channels: UInt16 = 2) -> Data {
    let align = bits / 8 * channels
    func le<T: FixedWidthInteger>(_ item: T) -> Data { withUnsafeBytes(of: item.littleEndian) { Data($0) } }
    var header = Data("RIFF".utf8)
    header += le(UInt32(38 + data.count))
    header += Data("WAVEfmt ".utf8)
    header += le(UInt32(18))
    header += le(codec)
    header += le(channels)
    header += le(UInt32(48000))
    header += le(UInt32(48000) * UInt32(align))
    header += le(align)
    header += le(bits)
    header += le(UInt16(0))
    header += Data("data".utf8)
    header += le(UInt32(data.count))
    return header + data
}

@main
enum MeterTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Fixture.wav")
        func inspect(_ bytes: Data) throws -> AudioMetrics {
            try bytes.write(to: file, options: .atomic)
            guard let metrics = Meter.measure(file) else { fatalError("No result for valid WAV") }
            let readback = try Data(contentsOf: file)
            precondition(bytes == readback && metrics.waveform.count == 320)
            precondition(metrics.waveform.allSatisfy { (0...1).contains($0) })
            _ = try JSONEncoder().encode(metrics)
            return metrics
        }
        precondition(Meter.measure(file) == nil)
        precondition(Meter.measure(root) == nil)
        try Data(repeating: 0, count: 1024).write(to: file)
        precondition(Meter.measure(file) == nil)
        let blank = try inspect(wav(Data(repeating: 0, count: 8)))
        precondition(blank.silent && blank.peakDB == nil && blank.waveform.allSatisfy { $0 == 0 })
        let link = root.appendingPathComponent("link.wav")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        precondition(Meter.measure(link) == nil)
        let invalid = try inspect(wav([Float.nan, Float.infinity].withUnsafeBytes { Data($0) }))
        precondition(!invalid.silent && invalid.peakDB == nil && invalid.invalidSamples == 2)
        var surround = [Float](repeating: 0, count: 320 * 8)
        surround[221 * 8 + 7] = -0.5
        let wide = try inspect(wav(surround.withUnsafeBytes { Data($0) }, channels: 8))
        precondition(wide.waveform[221] == 0.5 && wide.waveform.filter { $0 > 0 }.count == 1)
        precondition(abs((wide.peakDB ?? 0) - 20 * log10(0.5)) < 1e-8)
        var track = [Float](repeating: 0, count: 2 * 32771)
        track[1] = -0.25
        track[2 * 16383] = 1
        track[2 * 16384] = -1
        track[2 * 26000] = .nan
        track[2 * 27000 + 1] = -.infinity
        track[track.count-1] = 1.5
        let metrics = try inspect(wav(track.withUnsafeBytes { Data($0) }))
        print("Float fixture", metrics.peakDB as Any, metrics.clippedSamples, metrics.invalidSamples)
        precondition(!metrics.silent && metrics.clippedSamples == 3 && metrics.invalidSamples == 2)
        precondition(abs((metrics.peakDB ?? 0) - 20 * log10(1.5)) < 1e-8)
        precondition(metrics.waveform.first == 0.25 && metrics.waveform.last == 1 && metrics.waveform[159] == 1)
        for depth in [16,24,32] {
            let b = depth / 8
            let near = Data(repeating: 255, count: b - 1) + Data([127])
            let full = Data(repeating: 0, count: b - 1) + Data([128])
            let integer = try inspect(wav(near + full, codec: 1, bits: UInt16(depth), channels: 1))
            print("PCM fixture", depth, integer.peakDB as Any, integer.clippedSamples)
            precondition(integer.peakDB == 0 && integer.clippedSamples == 1 && integer.invalidSamples == 0)
        }
        print("Meter tests passed.")
        for path in CommandLine.arguments.dropFirst() {
            let start = Date()
            guard let checked = Meter.measure(URL(fileURLWithPath: path)) else { fatalError("Cannot measure reference") }
            print("Reference", checked.peakDB as Any, checked.clippedSamples, checked.invalidSamples, Date().timeIntervalSince(start))
        }
    }
}
