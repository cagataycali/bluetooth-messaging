import AVFoundation
import BluetoothMessaging

/// Live voice is 16 kHz mono in Opus packets of 20 ms, three to a stream packet.
enum Voice {
    static let rate = 16000.0, frame = 320, framesPerPacket = 3
    static let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    static let opus: AVAudioFormat = {
        var d = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
                                            mFramesPerPacket: UInt32(frame), mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        return AVAudioFormat(streamDescription: &d)!
    }()
    static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(max(1, samples.count)))!
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return b
    }
    static func samples(_ b: AVAudioPCMBuffer) -> [Float] {
        b.frameLength == 0 ? [] : Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
    }
    /// 0 to 1, for drawing.
    static func level(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        return min(1, max(0, (20 * log10(max(rms, 1e-5)) + 50) / 40))
    }
}

final class OpusEncoder {
    private let converter = AVAudioConverter(from: Voice.pcm, to: Voice.opus)
    private var rest: [Float] = []
    init() { converter?.bitRate = 16000 }

    /// Takes any number of samples and returns the packets that became complete.
    func encode(_ samples: [Float]) -> [Data] {
        rest += samples
        var out: [Data] = []
        while rest.count >= Voice.frame {
            if let p = packet(Array(rest.prefix(Voice.frame))) { out.append(p) }
            rest.removeFirst(Voice.frame)
        }
        return out
    }
    private func packet(_ samples: [Float]) -> Data? {
        guard let converter else { return nil }
        let out = AVAudioCompressedBuffer(format: Voice.opus, packetCapacity: 1, maximumPacketSize: converter.maximumOutputPacketSize)
        guard converter.feed(Voice.buffer(samples), into: out), out.packetCount == 1 else { return nil }
        return Data(bytes: out.data, count: Int(out.byteLength))
    }
}

final class OpusDecoder {
    private let converter = AVAudioConverter(from: Voice.opus, to: Voice.pcm)
    private var header: UInt8 = 0x48 // wideband speech, 20 ms, mono

    func decode(_ packet: Data) -> [Float] {
        guard let converter, let first = packet.first else { return conceal() }
        let b = AVAudioCompressedBuffer(format: Voice.opus, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.copyBytes(to: b.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
        b.byteLength = UInt32(packet.count)
        b.packetCount = 1
        b.packetDescriptions![0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        let out = AVAudioPCMBuffer(pcmFormat: Voice.pcm, frameCapacity: AVAudioFrameCount(Voice.frame * 6))!
        guard converter.feed(b, into: out), out.frameLength > 0 else { converter.reset(); return [Float](repeating: 0, count: Voice.frame) }
        header = first
        return Voice.samples(out)
    }
    /// 20 ms to cover a lost packet. A packet that consists of its header alone tells the decoder to
    /// continue the last sound and fade it out.
    func conceal() -> [Float] { decode(Data([header])) }
}

extension AVAudioConverter {
    /// Convert one buffer and keep the converter ready for the next.
    func feed(_ input: AVAudioBuffer, into output: AVAudioBuffer) -> Bool {
        var given = false, error: NSError?
        let s = convert(to: output, error: &error) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : input
        }
        return s != .error
    }
}

/// Turns microphone samples into the packets of one stream.
struct VoiceSender {
    let stream = UInt16.random(in: 0...UInt16.max)
    private let encoder = OpusEncoder()
    private var frames: [Data] = [], sequence: UInt16 = 0

    mutating func add(_ samples: [Float]) -> [StreamPacket] {
        frames += encoder.encode(samples).filter { $0.count <= 100 } // three have to fit in a packet
        var out: [StreamPacket] = []
        while frames.count >= Voice.framesPerPacket { out.append(next([])) }
        return out
    }
    /// The last packet. Send it three times.
    mutating func finish() -> StreamPacket { next(.end) }

    private mutating func next(_ flags: StreamPacket.Flags) -> StreamPacket {
        let data = frames.prefix(Voice.framesPerPacket).reduce(into: Data()) { $0.append(UInt8($1.count)); $0.append($1) }
        frames.removeFirst(min(Voice.framesPerPacket, frames.count))
        defer { sequence &+= 1 }
        return StreamPacket(codec: .opus, flags: sequence == 0 ? flags.union(.start) : flags, stream: stream, sequence: sequence, data: data)
    }
}

/// Turns the packets of one stream back into sound.
final class VoiceReceiver {
    enum Next: Equatable { case samples([Float]), wait, done }
    let stream: UInt16
    private let decoder = OpusDecoder()
    private var jitter = JitterBuffer(depth: 3), last = Date()
    private(set) var concealed = 0
    init(stream: UInt16) { self.stream = stream }

    func push(_ p: StreamPacket) { last = Date(); jitter.push(p) }
    /// The next 60 ms, or less at the end of the stream.
    func next() -> Next {
        switch jitter.pop() {
        case .packet(let d, _):
            var out: [Float] = [], d = d
            while let n = d.first.map(Int.init), n > 0, d.count > n {
                out += decoder.decode(Data(d.dropFirst().prefix(n)))
                d = Data(d.dropFirst(1 + n))
            }
            return .samples(out)
        case .lost:
            concealed += 1
            return .samples((0..<Voice.framesPerPacket).flatMap { _ in decoder.conceal() })
        case .wait: return Date().timeIntervalSince(last) > 2 ? .done : .wait
        case .done: return .done
        }
    }
}
