import AVFoundation
import CoreTransferable
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Bluetooth carries tens of kilobytes per second, so media is made small before sending.
enum Media {
    static func image(_ data: Data, maxSide: Int = 1600) -> URL? {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil), let img = thumbnail(s, maxSide) else { return nil }
        let u = Files.new("jpg")
        // Re-encoding also removes location and camera metadata.
        guard let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        return CGImageDestinationFinalize(d) ? u : nil
    }
    static func thumbnail(_ s: CGImageSource, _ side: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }
    static func video(_ source: URL) async -> URL? {
        let asset = AVURLAsset(url: source)
        guard let e = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality) else { return nil }
        let u = Files.new("mp4")
        e.outputURL = u
        e.outputFileType = .mp4
        e.shouldOptimizeForNetworkUse = true
        e.metadataItemFilter = .forSharing()
        await e.export()
        return e.status == .completed ? u : nil
    }
    static func poster(_ u: URL) async -> UIImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: u))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 800, height: 800)
        return try? await UIImage(cgImage: g.image(at: .zero).image)
    }
}

struct PickedVideo: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { f in
            let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + f.file.pathExtension)
            try FileManager.default.copyItem(at: f.file, to: u)
            return PickedVideo(url: u)
        }
    }
}

@MainActor @Observable
final class Recorder {
    /// Live voice must not play into a recording.
    private(set) static var busy = false
    private(set) var started: Date? { didSet { Self.busy = started != nil } }
    private var rec: AVAudioRecorder?
    func start() async -> Bool {
        guard await AVAudioApplication.requestRecordPermission(), !Task.isCancelled, !Self.busy else { return false }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, options: [.defaultToSpeaker])
        try? s.setActive(true)
        rec = try? AVAudioRecorder(url: Files.new("m4a"), settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24000,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 24000])
        guard rec?.record() == true else {
            _ = finish(keep: false)
            return false
        }
        started = Date()
        return true
    }
    func finish(keep: Bool) -> URL? {
        let long = started.map { Date().timeIntervalSince($0) > 0.5 } ?? false
        rec?.stop()
        started = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        defer { rec = nil }
        if keep && long { return rec?.url }
        rec?.deleteRecording()
        return nil
    }
}

@MainActor @Observable
final class Player: NSObject, AVAudioPlayerDelegate {
    static let shared = Player()
    private(set) var playing: URL?
    private var p: AVAudioPlayer?
    func stop() { p?.stop(); playing = nil }
    func toggle(_ u: URL) {
        if playing == u { stop(); return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        p = try? AVAudioPlayer(contentsOf: u)
        p?.delegate = self
        playing = p?.play() == true ? u : nil
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { Task { @MainActor in self.playing = nil } }
}
