import AVFoundation
import Foundation

struct RecordingResult {
    let fileURLs: [URL]
    let durationSeconds: Double
}

final class VoiceRecorder {
    private let chunkSeconds = 3.0
    private let lock = NSLock()
    private let audioQueue = DispatchQueue(label: "dev.openvibe.audio-writer")
    private var engine: AVAudioEngine?
    private var fullFile: WavFileWriter?
    private var chunkFile: WavFileWriter?
    private var currentFileURL: URL?
    private var currentChunkURL: URL?
    private var completedChunkURLs: [URL] = []
    private var chunkFrameCount: AVAudioFramePosition = 0
    private var draftChunksEnabled = false
    private var recordingFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var startedAt: Date?

    func start(draftChunksEnabled: Bool) throws {
        if engine != nil {
            _ = stop()
        }

        cleanupSystemAudioScratchDirectories()
        startedAt = Date()
        self.draftChunksEnabled = draftChunksEnabled
        completedChunkURLs.removeAll()

        let baseURL = SettingsStore.shared.temporaryAudioDirectoryURL()
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)

        let url = baseURL.appendingPathComponent("openvibe-\(UUID().uuidString).wav")
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard let recordingFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: recordingFormat) else {
            throw NSError(
                domain: "OpenVibe",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Could not configure microphone audio conversion."]
            )
        }

        let fullFile = try WavFileWriter(url: url, sampleRate: recordingFormat.sampleRate, channelCount: 1)
        self.fullFile = fullFile
        self.currentFileURL = url
        self.recordingFormat = recordingFormat
        self.converter = converter
        if draftChunksEnabled {
            try openNewChunkLocked(format: recordingFormat)
        }

        inputNode.installTap(onBus: 0, bufferSize: 4_096, format: inputFormat) { [weak self] buffer, _ in
            guard let copiedBuffer = self?.copyBuffer(buffer) else { return }
            self?.audioQueue.async {
                self?.write(buffer: copiedBuffer)
            }
        }

        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    func stop() -> RecordingResult? {
        let duration = currentDuration
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil

        let draftChunksToDelete: [URL] = audioQueue.sync {
            try? fullFile?.finalize()
            try? chunkFile?.finalize()
            fullFile = nil
            chunkFile = nil
            lock.lock()
            let urls = completedChunkURLs + [currentChunkURL].compactMap { $0 }
            completedChunkURLs.removeAll()
            lock.unlock()
            currentChunkURL = nil
            chunkFrameCount = 0
            draftChunksEnabled = false
            recordingFormat = nil
            converter = nil
            return urls
        }

        for url in draftChunksToDelete {
            try? FileManager.default.removeItem(at: url)
        }

        startedAt = nil
        guard let currentFileURL else { return nil }
        self.currentFileURL = nil
        return RecordingResult(fileURLs: [currentFileURL], durationSeconds: duration)
    }

    func drainCompletedDraftChunks() -> [URL] {
        lock.lock()
        let urls = completedChunkURLs
        completedChunkURLs.removeAll()
        lock.unlock()
        return urls
    }

    var currentDuration: Double {
        guard let startedAt else { return 0 }
        return Date().timeIntervalSince(startedAt)
    }

    private func write(buffer: AVAudioPCMBuffer) {
        guard let convertedBuffer = convert(buffer: buffer) else { return }

        do {
            try fullFile?.write(from: convertedBuffer)
            if draftChunksEnabled {
                try chunkFile?.write(from: convertedBuffer)
            }
        } catch {
            return
        }

        guard draftChunksEnabled else { return }
        guard let format = recordingFormat else { return }
        chunkFrameCount += AVAudioFramePosition(convertedBuffer.frameLength)
        let chunkDuration = Double(chunkFrameCount) / format.sampleRate
        guard chunkDuration >= chunkSeconds else { return }

        closeCurrentChunkLocked()
        try? openNewChunkLocked(format: format)
    }

    private func openNewChunkLocked(format: AVAudioFormat) throws {
        let baseURL = SettingsStore.shared.temporaryAudioDirectoryURL()
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let url = baseURL.appendingPathComponent("openvibe-draft-\(UUID().uuidString).wav")
        chunkFile = try WavFileWriter(url: url, sampleRate: format.sampleRate, channelCount: 1)
        currentChunkURL = url
        chunkFrameCount = 0
    }

    private func closeCurrentChunkLocked() {
        guard let url = currentChunkURL else { return }
        try? chunkFile?.finalize()
        chunkFile = nil
        lock.lock()
        completedChunkURLs.append(url)
        lock.unlock()
        currentChunkURL = nil
        chunkFrameCount = 0
    }

    private func convert(buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter, let recordingFormat else {
            return nil
        }

        let ratio = recordingFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(max(1, Double(buffer.frameLength) * ratio + 512))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: recordingFormat, frameCapacity: capacity) else {
            return nil
        }

        var didProvideInput = false
        var conversionError: NSError?
        let inputBlock: AVAudioConverterInputBlock = { _, status in
            if didProvideInput {
                status.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            status.pointee = .haveData
            return buffer
        }

        converter.convert(to: outputBuffer, error: &conversionError, withInputFrom: inputBlock)
        guard conversionError == nil, outputBuffer.frameLength > 0 else {
            return nil
        }
        return outputBuffer
    }

    private func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            return nil
        }
        copy.frameLength = buffer.frameLength

        let sourceBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let destinationBuffers = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard sourceBuffers.count == destinationBuffers.count else { return nil }

        for index in 0..<sourceBuffers.count {
            guard let source = sourceBuffers[index].mData,
                  let destination = destinationBuffers[index].mData else {
                continue
            }
            let byteCount = Int(sourceBuffers[index].mDataByteSize)
            memcpy(destination, source, byteCount)
            destinationBuffers[index].mDataByteSize = sourceBuffers[index].mDataByteSize
        }

        return copy
    }

    private func cleanupSystemAudioScratchDirectories() {
        let fileManager = FileManager.default
        let tempURL = fileManager.temporaryDirectory
        guard let entries = try? fileManager.contentsOfDirectory(
            at: tempURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for url in entries where url.lastPathComponent.hasPrefix("TemporaryDirectory.") {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
                  values.isDirectory == true,
                  let contents = try? fileManager.contentsOfDirectory(atPath: url.path),
                  contents.allSatisfy({ $0 == ".keep-directory" }) else {
                continue
            }
            try? fileManager.removeItem(at: url)
        }
    }
}

private final class WavFileWriter {
    private let fileHandle: FileHandle
    private let sampleRate: UInt32
    private let channelCount: UInt16
    private var dataByteCount: UInt32 = 0
    private var isFinalized = false

    init(url: URL, sampleRate: Double, channelCount: UInt16) throws {
        self.sampleRate = UInt32(sampleRate)
        self.channelCount = channelCount
        FileManager.default.createFile(atPath: url.path, contents: nil)
        fileHandle = try FileHandle(forWritingTo: url)
        try writeHeader(dataByteCount: 0)
    }

    func write(from buffer: AVAudioPCMBuffer) throws {
        guard !isFinalized,
              let channels = buffer.floatChannelData,
              buffer.format.channelCount > 0 else {
            return
        }

        var data = Data()
        data.reserveCapacity(Int(buffer.frameLength) * Int(channelCount) * MemoryLayout<Int16>.size)

        for frame in 0..<Int(buffer.frameLength) {
            for channel in 0..<Int(channelCount) {
                let sourceChannel = min(channel, Int(buffer.format.channelCount) - 1)
                let sample = max(-1.0, min(1.0, channels[sourceChannel][frame]))
                var intSample = Int16(sample * Float(Int16.max)).littleEndian
                withUnsafeBytes(of: &intSample) { data.append(contentsOf: $0) }
            }
        }

        try fileHandle.write(contentsOf: data)
        dataByteCount += UInt32(data.count)
    }

    func finalize() throws {
        guard !isFinalized else { return }
        isFinalized = true
        try fileHandle.seek(toOffset: 0)
        try writeHeader(dataByteCount: dataByteCount)
        try fileHandle.close()
    }

    private func writeHeader(dataByteCount: UInt32) throws {
        var header = Data()
        header.append(Data("RIFF".utf8))
        appendUInt32(36 + dataByteCount, to: &header)
        header.append(Data("WAVE".utf8))
        header.append(Data("fmt ".utf8))
        appendUInt32(16, to: &header)
        appendUInt16(1, to: &header)
        appendUInt16(channelCount, to: &header)
        appendUInt32(sampleRate, to: &header)
        appendUInt32(sampleRate * UInt32(channelCount) * 2, to: &header)
        appendUInt16(channelCount * 2, to: &header)
        appendUInt16(16, to: &header)
        header.append(Data("data".utf8))
        appendUInt32(dataByteCount, to: &header)
        try fileHandle.write(contentsOf: header)
    }

    private func appendUInt16(_ value: UInt16, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private func appendUInt32(_ value: UInt32, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }
}
