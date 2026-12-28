import AudioToolbox
import AVFoundation
import CoreAudio

/// Records what the Mac is playing into a WAV file, using macOS's own process tap: no driver, one permission prompt.
///
/// A tap delivers the mix of every process's output. It is read through a private aggregate device made for the
/// recording and removed afterwards. Sound keeps playing through the speakers as usual.
nonisolated final class SystemAudioRecorder: @unchecked Sendable {
    struct Failure: Error { let message: String }

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var procedure: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private let queue = DispatchQueue(label: "org.froeh.stems.recorder", qos: .userInitiated)
    private let lock = NSLock()
    private var loudest: Float = 0
    private var frames: Int64 = 0
    private var rate: Double = 48000

    nonisolated init() {}

    /// The loudest sample since the last call (0 to 1), for the level meter.
    nonisolated func takeLevel() -> Float { lock.withLock { defer { loudest = 0 }; return loudest } }
    nonisolated var seconds: Double { lock.withLock { Double(frames) / rate } }

    nonisolated func start(writingTo url: URL) throws {
        // The tap: everything the Mac plays, in stereo, except this app's own playback.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.ownProcess().map { [$0] } ?? [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "macOS wouldn't start a recording of system audio")
        self.tap = tap

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format), "The recording has no audio format")
        guard let tapFormat = AVAudioFormat(streamDescription: &format) else { throw Failure(message: "The recording has no audio format") }

        // The aggregate device that carries the tap. It follows the current output so the two stay in time.
        let output = try Self.defaultOutputUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Stems recording",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), "macOS wouldn't open the recording device")
        self.device = device

        // 24-bit WAV at the tap's own sample rate.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: tapFormat.sampleRate, AVNumberOfChannelsKey: tapFormat.channelCount,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: tapFormat.commonFormat, interleaved: tapFormat.isInterleaved)
        self.file = file
        lock.withLock { rate = tapFormat.sampleRate; frames = 0; loudest = 0 }

        var procedure: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procedure, device, queue) { [weak self] _, input, _, _, _ in
            guard let self else { return }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: tapFormat, bufferListNoCopy: input, deallocator: nil) else {
                NSLog("stems: no buffer; buffers=%d bytes=%d format=%@", input.pointee.mNumberBuffers, input.pointee.mBuffers.mDataByteSize, tapFormat.description)
                return
            }
            try? file.write(from: buffer)
            var peak: Float = 0
            if let channels = buffer.floatChannelData {
                let count = Int(buffer.frameLength) * (tapFormat.isInterleaved ? Int(tapFormat.channelCount) : 1)
                for channel in 0..<(tapFormat.isInterleaved ? 1 : Int(tapFormat.channelCount)) {
                    for i in 0..<count { peak = max(peak, abs(channels[channel][i])) }
                }
            }
            self.lock.withLock { self.loudest = max(self.loudest, peak); self.frames += Int64(buffer.frameLength) }
        }, "macOS wouldn't read the recording")
        self.procedure = procedure
        try check(AudioDeviceStart(device, procedure), "The recording wouldn't start")
        NSLog("stems: recording started; tap=%d device=%d format=%@", tap, device, tapFormat.description)
    }

    /// Stops and removes the tap and its device. Safe to call twice.
    nonisolated func stop() {
        if device != kAudioObjectUnknown {
            if let procedure {
                AudioDeviceStop(device, procedure)
                AudioDeviceDestroyIOProcID(device, procedure)
            }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        queue.sync {}          // let the last block finish before the file closes
        procedure = nil; device = AudioObjectID(kAudioObjectUnknown); tap = AudioObjectID(kAudioObjectUnknown); file = nil
    }

    private nonisolated func check(_ status: OSStatus, _ message: String) throws {
        if status != noErr { stop(); throw Failure(message: "\(message) (error \(status)).") }
    }

    private nonisolated static func ownProcess() -> AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private nonisolated static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else {
            throw Failure(message: "No sound output was found.")
        }
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else {
            throw Failure(message: "No sound output was found.")
        }
        return uid.takeRetainedValue() as String
    }
}
