// Speaker voiceprints, adapted from Cicada (https://github.com/wquguru/cicada), Apache License 2.0.
// The embedding model is WeSpeaker ResNet34-LM trained on VoxCeleb, licensed CC BY 4.0, bundled as
// Resources/SpeakerEmbedding.mlpackage exactly as Cicada ships it.

import Accelerate
import AVFoundation
import CoreML
import Foundation

/// Kaldi-compatible log mel filterbank (80 bins, 25 ms povey window, 10 ms shift, dither off),
/// the features WeSpeaker was trained on. Any drift from Kaldi degrades every embedding.
enum Fbank {
    static let bins = 80
    static let frameLength = 400
    static let shift = 160
    private static let fftSize = 512
    private static let fftLog2 = vDSP_Length(9)

    private static let window: [Float] = (0..<frameLength).map {
        pow(0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(frameLength - 1)), 0.85)
    }

    private static let melBanks: [Float] = {
        func mel(_ f: Double) -> Double { 1127 * log(1 + f / 700) }
        let cols = fftSize / 2 + 1
        let lo = mel(20), hi = mel(8000), delta = (hi - lo) / Double(bins + 1)
        var w = [Float](repeating: 0, count: bins * cols)
        for m in 0..<bins {
            let left = lo + Double(m) * delta, center = left + delta, right = center + delta
            for k in 0..<(fftSize / 2) {
                let x = mel(Double(k) * 16000 / Double(fftSize))
                let v = min((x - left) / (center - left), (right - x) / (right - center))
                if v > 0 { w[m * cols + k] = Float(v) }
            }
        }
        return w
    }()

    private static let setup = vDSP_create_fftsetup(fftLog2, FFTRadix(kFFTRadix2))

    /// Frames are row-major: `frames * bins` values. Empty when shorter than one frame.
    static func compute(_ samples: [Float]) -> [Float] {
        guard samples.count >= frameLength, let setup else { return [] }
        let frames = 1 + (samples.count - frameLength) / shift
        let cols = fftSize / 2 + 1
        var out = [Float](repeating: 0, count: frames * bins)
        var frame = [Float](repeating: 0, count: fftSize)
        var re = [Float](repeating: 0, count: fftSize / 2), im = re
        var power = [Float](repeating: 0, count: cols)
        var mels = [Float](repeating: 0, count: bins)
        for f in 0..<frames {
            let start = f * shift
            // Kaldi works on 16-bit sample values, so scale before the log.
            for i in 0..<frameLength { frame[i] = samples[start + i] * 32768 }
            for i in frameLength..<fftSize { frame[i] = 0 }
            var mean: Float = 0
            vDSP_meanv(frame, 1, &mean, vDSP_Length(frameLength))
            for i in 0..<frameLength { frame[i] -= mean }
            for i in stride(from: frameLength - 1, to: 0, by: -1) { frame[i] -= 0.97 * frame[i - 1] }
            frame[0] -= 0.97 * frame[0]
            vDSP_vmul(frame, 1, window, 1, &frame, 1, vDSP_Length(frameLength))
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    guard let real = rp.baseAddress, let imag = ip.baseAddress else { return }
                    var split = DSPSplitComplex(realp: real, imagp: imag)
                    frame.withUnsafeBytes { raw in
                        guard let pairs = raw.bindMemory(to: DSPComplex.self).baseAddress else { return }
                        vDSP_ctoz(pairs, 2, &split, 1, vDSP_Length(fftSize / 2))
                    }
                    vDSP_fft_zrip(setup, &split, 1, fftLog2, FFTDirection(FFT_FORWARD))
                }
            }
            // vDSP's real FFT returns twice the true values, hence the division by 4 on power.
            power[0] = re[0] * re[0] / 4
            power[cols - 1] = im[0] * im[0] / 4
            for k in 1..<(fftSize / 2) { power[k] = (re[k] * re[k] + im[k] * im[k]) / 4 }
            vDSP_mmul(melBanks, 1, power, 1, &mels, 1, vDSP_Length(bins), 1, vDSP_Length(cols))
            for b in 0..<bins { out[f * bins + b] = log(max(mels[b], .ulpOfOne)) }
        }
        return out
    }
}

/// Turns 16 kHz mono speech into a 256-dimensional unit voiceprint.
final class Voiceprints {
    static let sampleRate = 16_000.0
    static let minSeconds = 0.5
    static let maxSeconds = 20.0

    private let model: MLModel

    private init(model: MLModel) { self.model = model }

    /// Core ML can only run a compiled model, and compiling takes seconds, so the compiled copy is kept
    /// in `cacheDirectory` and rebuilt whenever it is missing or no longer loads.
    static func load(cacheDirectory: URL) throws -> Voiceprints {
        guard let package = Bundle.module.url(forResource: "SpeakerEmbedding", withExtension: "mlpackage", subdirectory: "Resources") else {
            throw AppError.message("The voice model is missing from the app. Reinstall Ultra Transcribe.")
        }
        let compiled = cacheDirectory.appendingPathComponent("SpeakerEmbedding.mlmodelc")
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        if let cached = try? MLModel(contentsOf: compiled, configuration: config) { return Voiceprints(model: cached) }
        do {
            let fresh = try MLModel.compileModel(at: package)
            let files = FileManager.default
            try files.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            if files.fileExists(atPath: compiled.path) { try files.removeItem(at: compiled) }
            try files.moveItem(at: fresh, to: compiled)
            return Voiceprints(model: try MLModel(contentsOf: compiled, configuration: config))
        } catch {
            throw AppError.message("The voice model could not be prepared: \(error.localizedDescription)")
        }
    }

    /// Nil for clips under half a second, where the model has too little to go on; only the first
    /// 20 seconds are used, which is plenty for a voiceprint and keeps the cost bounded.
    func embed(_ samples: [Float]) -> [Float]? {
        guard Double(samples.count) >= Self.minSeconds * Self.sampleRate else { return nil }
        var feats = Fbank.compute(Array(samples.prefix(Int(Self.maxSeconds * Self.sampleRate))))
        let frames = feats.count / Fbank.bins
        guard frames >= 50 else { return nil }
        // WeSpeaker expects per-utterance cepstral mean normalization.
        for b in 0..<Fbank.bins {
            var sum: Float = 0
            for f in 0..<frames { sum += feats[f * Fbank.bins + b] }
            let mean = sum / Float(frames)
            for f in 0..<frames { feats[f * Fbank.bins + b] -= mean }
        }
        guard let input = try? MLMultiArray(shape: [1, NSNumber(value: frames), NSNumber(value: Fbank.bins)], dataType: .float32) else { return nil }
        feats.withUnsafeBufferPointer { src in
            input.withUnsafeMutableBytes { dst, _ in dst.copyMemory(from: UnsafeRawBufferPointer(src)) }
        }
        guard let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["feats": input])),
              let embs = out.featureValue(for: "embs")?.multiArrayValue else { return nil }
        return SpeakerEmbedding.normalized((0..<embs.count).map { Float(truncating: embs[$0]) })
    }
}

enum VoiceAudio {
    /// Reads `from...to` seconds of any file AVAudioFile opens and returns 16 kHz mono floats.
    /// The span is clamped to the file, so a span past the end returns what exists, possibly nothing.
    /// Converting in chunks keeps memory flat even for an hour-long recording.
    static func samples(url: URL, from start: Double, to end: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        let first = AVAudioFramePosition((max(0, start) * source.sampleRate).rounded())
        let last = min(file.length, AVAudioFramePosition((max(0, end) * source.sampleRate).rounded()))
        guard last > first else { return [] }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Voiceprints.sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target) else {
            throw AppError.message("This recording's audio format can't be read for voices.")
        }
        // Without downmix the converter keeps only the first channel and drops anyone on the other.
        converter.downmix = true
        file.framePosition = first
        var remaining = last - first
        var readError: Error?
        let chunk: AVAudioFrameCount = 16_384
        let outCapacity = AVAudioFrameCount(Double(chunk) * Voiceprints.sampleRate / source.sampleRate) + 1_024
        var output: [Float] = []
        output.reserveCapacity(Int(Double(remaining) * Voiceprints.sampleRate / source.sampleRate) + 1)
        while true {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: outCapacity) else {
                throw AppError.message("There isn't enough memory to read this recording.")
            }
            var convertError: NSError?
            let status = converter.convert(to: buffer, error: &convertError) { wanted, inputStatus in
                let count = AVAudioFrameCount(min(AVAudioFramePosition(min(wanted, chunk)), remaining))
                guard count > 0, let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: count) else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: input, frameCount: count)
                } catch {
                    readError = error
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                guard input.frameLength > 0 else {
                    remaining = 0
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                remaining -= AVAudioFramePosition(input.frameLength)
                inputStatus.pointee = .haveData
                return input
            }
            if let data = buffer.floatChannelData, buffer.frameLength > 0 {
                output.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
            }
            if let failure = readError ?? convertError {
                throw AppError.message("The recording could not be read: \(failure.localizedDescription)")
            }
            switch status {
            case .haveData, .inputRanDry: continue
            case .endOfStream: return output
            case .error: throw AppError.message("The recording could not be converted for voices.")
            @unknown default: throw AppError.message("The recording could not be converted for voices.")
            }
        }
    }
}
