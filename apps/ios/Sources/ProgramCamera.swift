import AVFoundation
import SwiftUI

/// A fresh pixel buffer has no camera roll, EXIF or location metadata. Keep enough space
/// in the private 16 KiB envelope for base64 expansion and the user's question.
enum ProgramPhoto {
    static func jpeg(_ frame: CGImage) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIImage(cgImage: frame)
        let edge = max(image.size.width, image.size.height)
        for target in [448, 352, 256, 192, 144] {
            let scale = min(1, CGFloat(target) / edge)
            let size = CGSize(width: max(1, floor(image.size.width * scale)), height: max(1, floor(image.size.height * scale)))
            let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            for quality in [0.78, 0.58, 0.38] {
                if let data = small.jpegData(compressionQuality: quality), data.count <= ProgramExchange.photoLimit { return data }
            }
        }
        return nil
    }
}

struct ProgramAttachment: View {
    let photo: Data
    var compact = false
    var sentHeight: CGFloat = 144
    var remove: (() -> Void)?
    @State private var reviewing = false

    var body: some View {
        if let image = UIImage(data: photo) {
            Button { reviewing = true } label: {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: compact ? 50 : remove == nil ? sentHeight * 7 / 9 : 64,
                           height: compact ? 48 : remove == nil ? sentHeight : 78)
                    .clipShape(.rect(cornerRadius: 14)).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityLabel("View photo")
                .overlay(alignment: .topTrailing) {
                    if let remove {
                        Button(action: remove) {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 25, height: 25).background(.black.opacity(0.72), in: .circle)
                                .frame(width: 44, height: 44).contentShape(.rect)
                        }.accessibilityLabel("Remove photo").offset(x: compact ? 21 : 12, y: compact ? -5 : -12)
                    }
                }
                .sheet(isPresented: $reviewing) {
                    NavigationStack {
                        VStack(spacing: 18) {
                            Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 18))
                                .accessibilityLabel("Full photo")
                            if remove != nil {
                                Text("This is the photo that will go with your next question.")
                                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }
                        }.padding().navigationTitle("Photo").navigationBarTitleDisplayMode(.inline)
                            .toolbar { Button("Close photo") { reviewing = false } }
                    }
                }
        }
    }
}

/// This preview has no transport. Only the caller's Ask or hold-to-talk action can send the still.
struct ProgramCamera: View {
    @Binding var photo: Data?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var height
    @State private var source: FrameSource?
    @State private var frame: CGImage?
    @State private var error: String?
    @State private var generation = UUID()

    var body: some View {
        let wide = height == .compact
        let layout = wide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 18))
        VStack(spacing: wide ? 8 : 18) {
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Label("Preview", systemImage: "camera").font(.headline)
                Spacer()
                Button { source?.flip() } label: {
                    Image(systemName: "camera.rotate.fill").font(.title2).frame(width: 50, height: 44)
                }.accessibilityLabel("Switch camera")
            }.dynamicTypeSize(...DynamicTypeSize.xxLarge)
            layout {
                ZStack {
                    if let frame {
                        Image(decorative: frame, scale: 1).resizable().scaledToFit().clipShape(.rect(cornerRadius: 22))
                    } else if let error {
                        ContentUnavailableView("Camera unavailable", systemImage: "camera", description: Text(error))
                    } else {
                        ProgressView().tint(.white)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 18) {
                    Text("One photo goes with your next question.").font(.subheadline).multilineTextAlignment(.center)
                    Button {
                        guard let frame else { return }
                        guard let data = ProgramPhoto.jpeg(frame) else {
                            stop()
                            error = "Try reopening the camera."
                            return
                        }
                        photo = data
                        dismiss()
                    } label: {
                        Circle().fill(.white).padding(5).overlay(Circle().stroke(.white, lineWidth: 3)).frame(width: 70, height: 70)
                    }.disabled(frame == nil).accessibilityLabel("Take photo")
                }.frame(width: wide ? 205 : nil).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
        .padding().background(Color.black.ignoresSafeArea()).environment(\.colorScheme, .dark).tint(.white)
        .task(id: phase) {
            stop()
            guard phase == .active else { return }
            let token = generation
            #if targetEnvironment(simulator)
            let camera: FrameSource = TestPicture()
            #else
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                error = "Allow camera access for Mesh in Settings to attach a photo."
                return
            }
            guard !Task.isCancelled, token == generation else { return }
            let camera: FrameSource = Camera()
            camera.flip() // The walkie-talkie defaults to the front camera. Start here with the scene in front of the phone.
            #endif
            error = nil
            source = camera
            camera.start { buffer in
                guard let image = CGImage.from(buffer) else { return }
                Task { @MainActor in if token == generation { frame = image } }
            }
            try? await Task.sleep(for: .seconds(5))
            if token == generation && frame == nil { error = "The camera isn’t responding. Close the preview and try again." }
        }.onDisappear { stop() }
    }

    private func stop() {
        generation = UUID()
        source?.stop()
        source = nil
        frame = nil
    }
}
