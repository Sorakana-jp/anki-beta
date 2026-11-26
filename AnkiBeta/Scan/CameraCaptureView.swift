import AVFoundation
import ImageIO
import SwiftUI
import UIKit

struct CapturedShot: Identifiable {
    let id = UUID()
    let data: Data
    let date: Date
    let thumbnail: UIImage?
}

enum CapturedImageRenderer {
    static func downsample(_ data: Data, maxPixel: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

final class CameraController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    enum Status {
        case idle
        case ready
        case denied
        case unavailable
    }

    @Published var status: Status = .idle
    @Published var isCapturing = false

    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "com.sorakana.ankibeta.camera")
    private var isConfigured = false
    private var completion: ((Data?) -> Void)?

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.configureAndRun()
                    } else {
                        self?.status = .denied
                    }
                }
            }
        default:
            status = .denied
        }
    }

    func stop() {
        let session = session
        queue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configureAndRun() {
        queue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                guard self.configure() else {
                    DispatchQueue.main.async { self.status = .unavailable }
                    return
                }
                self.isConfigured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { self.status = .ready }
        }
    }

    private func configure() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input),
              session.canAddOutput(output) else {
            return false
        }
        session.addInput(input)
        session.addOutput(output)
        output.maxPhotoQualityPrioritization = .quality
        if (try? device.lockForConfiguration()) != nil {
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        }
        return true
    }

    func capture(completion: @escaping (Data?) -> Void) {
        guard !isCapturing, status == .ready else { return }
        isCapturing = true
        self.completion = completion
        queue.async { [weak self] in
            guard let self else { return }
            if let connection = self.output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            let settings = AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .balanced
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        DispatchQueue.main.async {
            self.isCapturing = false
            let handler = self.completion
            self.completion = nil
            handler?(data)
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer?.session = session
        view.previewLayer?.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}

/// Simple continuous camera: shoot, confirm or retake each photo, then save them all at once.
struct CameraCaptureView: View {
    let onFinish: ([CapturedShot]) -> Void
    let onCancel: () -> Void

    @StateObject private var camera = CameraController()
    @State private var shots: [CapturedShot] = []
    @State private var pending: CapturedShot?
    @State private var pendingImage: UIImage?
    @State private var isShowingGallery = false
    @State private var isConfirmingCancel = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                ZStack {
                    CameraPreview(session: camera.session)
                    statusOverlay
                }
                bottomBar
            }
            if let pending {
                reviewOverlay(pending)
            }
        }
        .statusBarHidden()
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
        .sheet(isPresented: $isShowingGallery) {
            CapturedGallery(shots: $shots)
        }
        .confirmationDialog(
            "撮影した\(shots.count)枚を破棄しますか？",
            isPresented: $isConfirmingCancel,
            titleVisibility: .visible
        ) {
            Button("破棄して閉じる", role: .destructive) { onCancel() }
            Button("撮影を続ける", role: .cancel) {}
        }
    }

    private var topBar: some View {
        HStack {
            Button("キャンセル") {
                if shots.isEmpty {
                    onCancel()
                } else {
                    isConfirmingCancel = true
                }
            }
            .foregroundStyle(.white)
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(height: 48)
    }

    private var bottomBar: some View {
        HStack {
            Button {
                isShowingGallery = true
            } label: {
                thumbnailStack
            }
            .disabled(shots.isEmpty)
            .frame(width: 88, alignment: .leading)

            Spacer()

            Button {
                capture()
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.white, lineWidth: 4)
                        .frame(width: 76, height: 76)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 62, height: 62)
                        .scaleEffect(camera.isCapturing ? 0.85 : 1)
                }
            }
            .disabled(camera.status != .ready || camera.isCapturing)
            .opacity(camera.status == .ready ? 1 : 0.4)

            Spacer()

            Button {
                onFinish(shots)
            } label: {
                Text(shots.isEmpty ? "保存" : "保存(\(shots.count))")
                    .fontWeight(.semibold)
            }
            .foregroundStyle(shots.isEmpty ? Color.gray : Color.white)
            .disabled(shots.isEmpty)
            .frame(width: 88, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
    }

    @ViewBuilder
    private var thumbnailStack: some View {
        if let thumbnail = shots.last?.thumbnail {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white, lineWidth: 1.5))
                .overlay(alignment: .topTrailing) {
                    Text("\(shots.count)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(Circle().fill(Color.accentColor))
                        .offset(x: 8, y: -8)
                }
        } else {
            Color.clear.frame(width: 54, height: 54)
        }
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch camera.status {
        case .idle:
            ProgressView().tint(.white)
        case .ready:
            EmptyView()
        case .denied:
            VStack(spacing: 12) {
                Text("カメラへのアクセスが許可されていません")
                    .font(.headline)
                Text("設定アプリでカメラへのアクセスを許可してください。")
                    .font(.subheadline)
                Button("設定を開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding()
        case .unavailable:
            Text("カメラを起動できませんでした。")
                .foregroundStyle(.white)
        }
    }

    private func reviewOverlay(_ shot: CapturedShot) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if let pendingImage {
                    Image(uiImage: pendingImage)
                        .resizable()
                        .scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
                Spacer(minLength: 0)
                HStack {
                    Button("再撮影") {
                        pending = nil
                        pendingImage = nil
                    }
                    Spacer()
                    Button("この写真を使う") {
                        shots.append(shot)
                        pending = nil
                        pendingImage = nil
                    }
                    .fontWeight(.semibold)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .padding(.vertical, 22)
            }
        }
    }

    private func capture() {
        camera.capture { data in
            guard let data else { return }
            let date = Date()
            Task {
                let images = await Task.detached(priority: .userInitiated) {
                    (CapturedImageRenderer.downsample(data, maxPixel: 240), CapturedImageRenderer.downsample(data, maxPixel: 1600))
                }.value
                pendingImage = images.1
                pending = CapturedShot(data: data, date: date, thumbnail: images.0)
            }
        }
    }
}

private struct CapturedGallery: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var shots: [CapturedShot]
    @State private var selection: UUID?

    var body: some View {
        NavigationStack {
            TabView(selection: $selection) {
                ForEach(shots) { shot in
                    CapturedGalleryPage(shot: shot)
                        .tag(Optional(shot.id))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(Color.black)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("削除", role: .destructive) { deleteCurrent() }
                        .disabled(shots.isEmpty)
                }
            }
            .onAppear { selection = shots.last?.id }
        }
    }

    private var title: String {
        guard let index = shots.firstIndex(where: { $0.id == selection }) else { return "撮影した写真" }
        return "\(index + 1) / \(shots.count)"
    }

    private func deleteCurrent() {
        guard let index = shots.firstIndex(where: { $0.id == selection }) else { return }
        shots.remove(at: index)
        if shots.isEmpty {
            dismiss()
        } else {
            selection = shots[min(index, shots.count - 1)].id
        }
    }
}

private struct CapturedGalleryPage: View {
    let shot: CapturedShot
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard image == nil else { return }
            let data = shot.data
            image = await Task.detached(priority: .userInitiated) {
                CapturedImageRenderer.downsample(data, maxPixel: 1600)
            }.value
        }
        .onDisappear { image = nil }
    }
}
