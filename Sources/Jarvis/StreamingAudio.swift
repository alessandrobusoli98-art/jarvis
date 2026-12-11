import AVFoundation
import AudioToolbox

/// Decodifica un mp3 che arriva a pezzi dalla rete in buffer PCM riproducibili subito,
/// così la voce parte al primo pezzo invece di aspettare il file intero.
/// Non è thread-safe: va usato da un solo flusso alla volta (quello che scarica).
final class MP3StreamDecoder {
    private var stream: AudioFileStreamID?
    private var inFormat: AVAudioFormat?
    private(set) var outFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var framesPerPacket: AVAudioFrameCount = 1152
    private(set) var failed = false
    private var output: [AVAudioPCMBuffer] = []

    init() {
        let me = Unmanaged.passUnretained(self).toOpaque()
        if AudioFileStreamOpen(me, mp3PropertyProc, mp3PacketsProc, kAudioFileMP3Type, &stream) != noErr { failed = true }
    }

    deinit { if let stream { AudioFileStreamClose(stream) } }

    /// Aggiunge byte scaricati; restituisce i buffer PCM pronti.
    func feed(_ data: Data) -> [AVAudioPCMBuffer] {
        guard let stream, !failed, !data.isEmpty else { return [] }
        let status = data.withUnsafeBytes { raw -> OSStatus in
            AudioFileStreamParseBytes(stream, UInt32(raw.count), raw.baseAddress!, [])
        }
        if status != noErr { failed = true }
        defer { output.removeAll() }
        return output
    }

    /// Fine del download: svuota il decodificatore (l'mp3 trattiene qualche fotogramma).
    func finish() -> [AVAudioPCMBuffer] {
        guard let converter, let outFormat, !failed else { return [] }
        var result: [AVAudioPCMBuffer] = []
        for _ in 0..<4 {
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: framesPerPacket * 4) else { break }
            var err: NSError?
            let st = converter.convert(to: out, error: &err) { _, s in s.pointee = .endOfStream; return nil }
            if out.frameLength > 0 { result.append(out) }
            if st != .haveData { break }
        }
        return result
    }

    fileprivate func propertyChanged(_ id: AudioFileStreamPropertyID) {
        guard id == kAudioFileStreamProperty_ReadyToProducePackets, let stream else { return }
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &asbd) == noErr,
              let inF = AVAudioFormat(streamDescription: &asbd),
              let outF = AVAudioFormat(standardFormatWithSampleRate: asbd.mSampleRate, channels: max(1, asbd.mChannelsPerFrame)),
              let conv = AVAudioConverter(from: inF, to: outF) else { failed = true; return }
        if asbd.mFramesPerPacket > 0 { framesPerPacket = asbd.mFramesPerPacket }
        inFormat = inF
        outFormat = outF
        converter = conv
    }

    fileprivate func packets(bytes: UInt32, count: UInt32, data: UnsafeRawPointer,
                             descs: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
        guard let inFormat, let outFormat, let converter, count > 0 else { return }
        var maxPacket = 0
        if let descs { for i in 0..<Int(count) { maxPacket = max(maxPacket, Int(descs[i].mDataByteSize)) } }
        else { maxPacket = Int(bytes / count) }
        let input = AVAudioCompressedBuffer(format: inFormat, packetCapacity: AVAudioPacketCount(count), maximumPacketSize: max(maxPacket, 1))
        memcpy(input.data, data, Int(bytes))
        if let out = input.packetDescriptions {
            if let descs {
                for i in 0..<Int(count) { out[i] = descs[i] }
            } else {
                let size = bytes / count
                for i in 0..<Int(count) {
                    out[i] = AudioStreamPacketDescription(mStartOffset: Int64(UInt32(i) * size), mVariableFramesInPacket: 0, mDataByteSize: size)
                }
            }
        }
        input.packetCount = AVAudioPacketCount(count)
        input.byteLength = bytes
        guard let pcm = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: framesPerPacket * (count + 2)) else { return }
        var supplied = false
        var err: NSError?
        let st = converter.convert(to: pcm, error: &err) { _, s in
            if supplied { s.pointee = .noDataNow; return nil }
            supplied = true
            s.pointee = .haveData
            return input
        }
        if st == .error { failed = true; return }
        if pcm.frameLength > 0 { output.append(pcm) }
    }
}

private func mp3PropertyProc(_ client: UnsafeMutableRawPointer, _ stream: AudioFileStreamID,
                             _ id: AudioFileStreamPropertyID, _ flags: UnsafeMutablePointer<AudioFileStreamPropertyFlags>) {
    Unmanaged<MP3StreamDecoder>.fromOpaque(client).takeUnretainedValue().propertyChanged(id)
}

private func mp3PacketsProc(_ client: UnsafeMutableRawPointer, _ bytes: UInt32, _ count: UInt32, _ data: UnsafeRawPointer,
                            _ descs: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
    Unmanaged<MP3StreamDecoder>.fromOpaque(client).takeUnretainedValue().packets(bytes: bytes, count: count, data: data, descs: descs)
}
