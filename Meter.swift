import Foundation
import Darwin
import AudioToolbox

struct AudioMetrics: Codable, Sendable {
    let waveform: [Float]      // Linear sample peaks across all channels, capped at 1 for display.
    let peakDB: Double?        // Uncapped sample dBFS. Nil when no finite nonzero sample exists.
    let clippedSamples: Int   // Count of finite samples at or above full scale.
    let invalidSamples: Int
    let silent: Bool
}

enum Meter {
    private static let bins = 320
    private static let blockFrames = 16_384

    /// Bounded-memory local read. An unavailable or incomplete file has no meter result.
    static func measure(_ url: URL) -> AudioMetrics? {
        var before = stat()
        guard url.isFileURL, lstat(url.path, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
              before.st_size >= 44 else { return nil }
        let byteCount = Int(before.st_size)
        var handle: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &handle) == noErr, let file = handle else { return nil }
        defer { ExtAudioFileDispose(file) }

        var fmt = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: fmt))
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &fmt) == noErr,
              fmt.mFormatID == kAudioFormatLinearPCM, fmt.mBytesPerFrame > 0,
              fmt.mSampleRate.isFinite, fmt.mSampleRate > 0,
              (1...128).contains(fmt.mChannelsPerFrame) else { return nil }

        var length: Int64 = 0
        size = UInt32(MemoryLayout.size(ofValue: length))
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &length) == noErr,
              length > 0, length < Int.max / bins,
              length <= byteCount / Int(fmt.mBytesPerFrame) else { return nil }

        // Keep integers as integers. Core Audio can round a near-full-scale PCM32
        // sample up to 1.0 even on the way to Float64.
        let integer = fmt.mFormatFlags & kAudioFormatFlagIsFloat == 0
        let channels = Int(fmt.mChannelsPerFrame)
        let sampleBytes = integer ? MemoryLayout<Int32>.stride : MemoryLayout<Double>.stride
        let flags = integer ? kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian
                            : kAudioFormatFlagsNativeFloatPacked
        let bytesPerFrame = channels * sampleBytes
        var client = AudioStreamBasicDescription(mSampleRate: fmt.mSampleRate,
            mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags,
            mBytesPerPacket: UInt32(bytesPerFrame), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(bytesPerFrame), mChannelsPerFrame: fmt.mChannelsPerFrame,
            mBitsPerChannel: UInt32(sampleBytes * 8), mReserved: 0)
        guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout.size(ofValue: client)), &client) == noErr else { return nil }

        let frames = Int(length)
        var display = [Float](repeating: 0, count: bins)
        var samples = Data(count: bytesPerFrame * blockFrames)
        var peak = 0.0, fullScale = 0, invalid = 0, offset = 0
        let complete = samples.withUnsafeMutableBytes { (data: UnsafeMutableRawBufferPointer) -> Bool in
            guard let base = data.baseAddress else { return false }
            while offset < frames {
                if Task.isCancelled { return false }
                let request = min(blockFrames, frames - offset)
                var count = UInt32(request)
                var buffers = AudioBufferList(mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: fmt.mChannelsPerFrame,
                                          mDataByteSize: UInt32(request * bytesPerFrame), mData: base))
                guard ExtAudioFileRead(file, &count, &buffers) == noErr, count > 0, count <= request,
                      buffers.mBuffers.mDataByteSize >= Int(count) * bytesPerFrame else { return false }
                // Segment each block at exact frame boundaries. A bin may span several reads.
                let stop = offset + Int(count)
                var current = offset
                while current < stop {
                    let bin = current * bins / frames
                    let end = min(stop, ((bin + 1) * frames + bins - 1) / bins)
                    var high = 0.0
                    for i in ((current - offset) * channels)..<((end - offset) * channels) {
                        let amplitude = integer
                            ? abs(Double(base.load(fromByteOffset: 4 * i, as: Int32.self))) / 2_147_483_648
                            : abs(base.load(fromByteOffset: 8 * i, as: Double.self))
                        if !amplitude.isFinite { invalid += 1; continue }
                        if amplitude >= 1 { fullScale += 1 }
                        high = max(high, amplitude)
                    }
                    display[bin] = max(display[bin], Float(min(1, high)))
                    peak = max(peak, high)
                    current = end
                }
                offset = stop
            }
            return true
        }
        var after = stat()
        guard complete, lstat(url.path, &after) == 0, before.st_dev == after.st_dev,
              before.st_ino == after.st_ino, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { return nil }
        return AudioMetrics(waveform: display, peakDB: peak > 0 ? 20 * log10(peak) : nil,
                            clippedSamples: fullScale, invalidSamples: invalid, silent: peak == 0 && invalid == 0)
    }
}
