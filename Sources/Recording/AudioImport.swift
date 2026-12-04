import AVFoundation

enum AudioImport {
    static func convert(source: URL, destination: URL) throws -> Double {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let output = try AVAudioFile(forWriting: destination, settings: format.settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { throw AppError.message("Could not allocate an audio import buffer.") }
        while input.framePosition < input.length {
            try Task.checkCancellation()
            try input.read(into: buffer)
            try output.write(from: buffer)
        }
        return Double(input.length) / format.sampleRate
    }
    /// A small upload copy of a track for cloud transcription: mono 16 kHz AAC at 32 kbps, about 14 MB an hour.
    static func speechClip(source: URL, destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let output = try AVAudioFile(forWriting: destination, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000],
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let converter = AVAudioConverter(from: input.processingFormat, to: output.processingFormat),
              let chunk = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16384),
              let converted = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: AVAudioFrameCount(16384 * 16000 / input.processingFormat.sampleRate) + 2048)
        else { throw AppError.message("Could not prepare this recording for upload.") }
        converter.downmix = true
        var finished = false
        while true {
            try Task.checkCancellation()
            var failure: NSError?
            let status = converter.convert(to: converted, error: &failure) { _, state in
                guard !finished, input.framePosition < input.length, (try? input.read(into: chunk)) != nil, chunk.frameLength > 0 else {
                    finished = true
                    state.pointee = .endOfStream
                    return nil
                }
                state.pointee = .haveData
                return chunk
            }
            if status == .error { throw failure ?? AppError.message("Could not prepare this recording for upload.") }
            if converted.frameLength > 0 { try output.write(from: converted) }
            if status == .endOfStream || (finished && converted.frameLength == 0) { break }
        }
    }
}
