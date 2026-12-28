import AppKit
import AVFoundation
import SwiftUI

/// A quick look in the camera. It runs only while the mirror is on screen, and nothing is recorded.
final class Mirror: ObservableObject {
    @Published private(set) var on = false
    @Published private(set) var denied = false
    let session = AVCaptureSession()
    private var wanted = false      // the island may close while macOS is still asking for permission
    private let queue = DispatchQueue(label: "flexi.camera")

    func toggle() { on || denied ? stop() : start() }

    private func start() {
        wanted = true
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async {
                guard self.wanted else { return }
                self.denied = !ok
                self.on = ok
                guard ok else { return }
                self.queue.async {
                    if self.session.inputs.isEmpty, let cam = AVCaptureDevice.default(for: .video),
                       let input = try? AVCaptureDeviceInput(device: cam), self.session.canAddInput(input) {
                        self.session.addInput(input)
                    }
                    self.session.startRunning()
                }
            }
        }
    }

    func stop() {
        wanted = false
        denied = false
        guard on else { return }
        on = false
        queue.async { self.session.stopRunning() }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        v.layer = layer
        v.wantsLayer = true
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        guard let c = (v.layer as? AVCaptureVideoPreviewLayer)?.connection, c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false
        c.isVideoMirrored = true
    }
}
