// Adapted from YouRec, YouRec/CaptureSegmentWriter.swift and YouRec/CaptureAudio.swift, MIT, (c) 2026 Salvatore Sanfilippo.
// https://github.com/antirez/yourecapp, commit addcdecefb18a3e7a57983eac0dfc3ec1d9d8a21.
// Taken: how waiting sound is held and handed over, and the conversion to one fixed format after a change of microphone.
// Changed: sound passes through untouched until the format changes. No silence padding and no clock correction.
import AVFoundation
import CamCore
import Foundation

/// The sound track of one take. Not safe by itself: `SampleRecorder` calls it inside its lock.
final class TakeAudio {
    let input: AVAssetWriterInput
    private(set) var lastEnd = CMTime.invalid
    /// Seconds of sound that never reached the file, because the writer was too slow or the sound unreadable.
    private(set) var lostSeconds = 0.0
    var isEmpty: Bool { waiting.isEmpty }

    private let start: CMTime
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var isTooSlow = false
    private var waiting: [CMSampleBuffer] = []
    private var hasBadSound = false
    private static let longestWait = 5.0

    /// `start` is the time of the first video frame, and `early` the sound that came before it was delivered.
    init(codec: VideoCodec, start: CMTime, early: [CMSampleBuffer]) throws {
        self.start = start
        let channels = early.last?.formatDescription?.audioStreamBasicDescription?.mChannelsPerFrame ?? 2
        let settings = Self.settings(for: codec, channels: min(max(Int(channels), 1), 2))
        input = try ObjC.catching("audio input") { AVAssetWriterInput(mediaType: .audio, outputSettings: settings) }
        input.expectsMediaDataInRealTime = true
        for sample in early { add(sample) }
    }

    /// Linear PCM beside ProRes, as Apple's own recordings have it. AAC beside HEVC.
    static func settings(for codec: VideoCodec, channels: Int) -> [String: Any] {
        var settings: [String: Any] = [AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels]
        if codec.isProRes {
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 24
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = false
            settings[AVLinearPCMIsNonInterleaved] = false
        } else {
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = 96_000 * channels
        }
        return settings
    }

    static func end(of sample: CMSampleBuffer) -> CMTime {
        guard let rate = sample.formatDescription?.audioStreamBasicDescription?.mSampleRate, rate > 0 else { return .invalid }
        return sample.presentationTimeStamp + CMTime(value: CMTimeValue(sample.numSamples), timescale: CMTimeScale(rate))
    }

    /// Keeps a sample until the writer wants it. Sound from before the first frame is dropped, and the writer
    /// trims a sample that crosses that moment.
    func add(_ sample: CMSampleBuffer) {
        let end = Self.end(of: sample)
        guard end.isNumeric, end > start else { return }
        // The picture matters more than a piece of sound that can't be read.
        do {
            if let sample = try matched(sample) { waiting.append(sample) }
        } catch {
            if !hasBadSound { Log.error(.record, "sound can't be converted", ["error": "\(error)"]) }
            hasBadSound = true
            lostSeconds += (end - sample.presentationTimeStamp).seconds
        }
        lastEnd = end
        while waiting.count > 1, (end - waiting[0].presentationTimeStamp).seconds > Self.longestWait {
            if !isTooSlow { Log.error(.record, "sound lost, the writer is too slow") }
            isTooSlow = true
            let lost = waiting.removeFirst()
            lostSeconds += (Self.end(of: lost) - lost.presentationTimeStamp).seconds
        }
    }

    /// Hands over what the writer takes right now. False: an append failed.
    func drain() throws -> Bool {
        while let next = waiting.first, input.isReadyForMoreMediaData {
            waiting.removeFirst()
            guard try ObjC.catching("append audio", { input.append(next) }) else { return false }
        }
        return true
    }

    // MARK: One format for the whole take

    /// Another microphone can bring another format in the middle of a take, and the writer would refuse it.
    /// nil = the converter keeps this piece back for the next one.
    private func matched(_ sample: CMSampleBuffer) throws -> CMSampleBuffer? {
        guard let description = sample.formatDescription else { throw RecordError.badSound }
        let new = AVAudioFormat(cmAudioFormatDescription: description)
        guard let format else {
            format = new
            return sample
        }
        if new == format { return sample }
        if converter?.inputFormat != new {
            Log.warning(.record, "sound format changed", ["from": "\(format)", "to": "\(new)"])
            guard let made = AVAudioConverter(from: new, to: format) else { throw RecordError.badSound }
            made.primeMethod = .none
            if new.channelCount == 1, format.channelCount == 2 { made.channelMap = [0, 0] }
            converter = made
        }
        guard let converter else { throw RecordError.badSound }
        return try Self.convert(sample, from: new, with: converter)
    }

    private static func convert(_ sample: CMSampleBuffer, from: AVAudioFormat,
                                with converter: AVAudioConverter) throws -> CMSampleBuffer? {
        let count = AVAudioFrameCount(sample.numSamples)
        guard let source = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: count) else { throw RecordError.badSound }
        source.frameLength = count
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
                                                           into: source.mutableAudioBufferList) == noErr
        else { throw RecordError.badSound }
        let to = converter.outputFormat
        let capacity = AVAudioFrameCount((Double(count) * to.sampleRate / from.sampleRate).rounded(.up)) + 128
        guard let target = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: capacity) else { throw RecordError.badSound }
        let feed = PCMFeed(source)
        var failure: NSError?
        let status = converter.convert(to: target, error: &failure) { wanted, inputStatus in
            let part = feed.next(wanted)
            inputStatus.pointee = part == nil ? .noDataNow : .haveData
            return part
        }
        guard status != .error else { throw failure ?? RecordError.badSound }
        guard target.frameLength > 0 else { return nil }
        return try makeSample(target, at: sample.presentationTimeStamp)
    }

    private static func makeSample(_ pcm: AVAudioPCMBuffer, at time: CMTime) throws -> CMSampleBuffer {
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(pcm.format.sampleRate)),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var size = Int(pcm.format.streamDescription.pointee.mBytesPerFrame)
        let hasSizes = pcm.format.isInterleaved
        var made: CMSampleBuffer?
        let status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: pcm.format.formatDescription, sampleCount: CMItemCount(pcm.frameLength),
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: hasSizes ? 1 : 0,
            sampleSizeArray: &size, sampleBufferOut: &made)
        guard status == noErr, let made,
              CMSampleBufferSetDataBufferFromAudioBufferList(
                made, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: 0, bufferList: pcm.audioBufferList) == noErr,
              CMSampleBufferSetDataReady(made) == noErr else { throw RecordError.badSound }
        return made
    }
}

/// Hands one buffer to the converter in pieces, because it uses no more than it asked for and forgets the rest.
/// `@unchecked Sendable`: the converter calls back on the same thread, before `convert` returns.
private final class PCMFeed: @unchecked Sendable {
    private let source: AVAudioPCMBuffer
    private var used: AVAudioFrameCount = 0
    init(_ source: AVAudioPCMBuffer) { self.source = source }

    func next(_ wanted: AVAudioPacketCount) -> AVAudioPCMBuffer? {
        let count = min(wanted, source.frameLength - used)
        guard count > 0, let part = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: count) else { return nil }
        part.frameLength = count
        let bytesPerFrame = Int(source.format.streamDescription.pointee.mBytesPerFrame)
        let from = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(part.mutableAudioBufferList)
        for index in from.indices {
            if let start = from[index].mData, let target = to[index].mData {
                memcpy(target, start + Int(used) * bytesPerFrame, Int(count) * bytesPerFrame)
            }
        }
        used += count
        return part
    }
}
