import SwiftUI
import AVFoundation

#if os(iOS)
struct QRScannerView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var scannedCode: String?
    @State private var showingError = false
    @State private var errorMessage = ""
    @State private var exportCodes = ExportCodes()
    @State private var showingNextCode = false
    @State private var nextCodeMessage = ""
    @State private var isTorchOn = false
    @State private var camera = Camera.checking
    @State private var otherWay: OtherWay?

    private enum Camera { case checking, ready, denied, restricted, unavailable }
    /// Ways to add the account without the camera. They take this sheet's place, so closing
    /// them closes the sheet.
    private enum OtherWay { case image, manual }

    var body: some View {
        switch otherWay {
        case .image: QRImageImportView()
        case .manual: AddAccountView()
        case nil: scanner.task { await checkCamera() }
        }
    }

    /// Asks for access the first time. Without this the scanner stays black after "Don't Allow".
    private func checkCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { camera = .denied; return }
        case .denied: camera = .denied; return
        default: camera = .restricted; return
        }
        camera = AVCaptureDevice.default(for: .video) == nil ? .unavailable : .ready
    }

    private var isCameraBlocked: Bool { camera != .checking && camera != .ready }

    private var scanner: some View {
        NavigationStack {
            Group {
                switch camera {
                case .checking: Color.black.ignoresSafeArea()
                case .ready: cameraContent
                case .denied, .restricted, .unavailable: blockedContent
                }
            }
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .foregroundColor(isCameraBlocked ? nil : .white)
                }

                if camera == .ready {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            isTorchOn.toggle()
                        } label: {
                            Image(systemName: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        }
                        .foregroundColor(.white)
                        .accessibilityLabel(isTorchOn ? "Turn flashlight off" : "Turn flashlight on")
                    }
                }
            }
            .toolbarBackground(isCameraBlocked ? .automatic : .hidden, for: .navigationBar)
            .onChange(of: scannedCode) { oldValue, newValue in
                if let code = newValue {
                    processScannedCode(code)
                }
            }
            .alert("Error", isPresented: $showingError) {
                Button("OK") {
                    scannedCode = nil
                }
            } message: {
                Text(errorMessage)
            }
            .alert("More QR Codes to Scan", isPresented: $showingNextCode) {
                Button("Scan Next Code") { scannedCode = nil }
                Button("Done", role: .cancel) { dismiss() }
            } message: {
                Text(nextCodeMessage)
            }
        }
    }

    private var cameraContent: some View {
        ZStack {
            QRScannerRepresentable(
                scannedCode: $scannedCode,
                isTorchOn: $isTorchOn
            )
            .ignoresSafeArea()

            VStack {
                Spacer()

                // Scanning Frame
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.white, lineWidth: 3)
                    .frame(width: 250, height: 250)
                    .background(Color.clear)

                Spacer()

                // Instructions
                VStack(spacing: 8) {
                    Text("Scan QR Code")
                        .font(.headline)
                        .foregroundColor(.white)

                    Text("Position the QR code within the frame")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.8))
                }
                .padding()
                .background(Color.black.opacity(0.6))
                .cornerRadius(12)
                .padding(.bottom, 100)
            }
        }
    }

    private var blockedTitle: String {
        switch camera {
        case .denied: return "Camera Access Is Off"
        case .restricted: return "Camera Is Restricted"
        default: return "Camera Unavailable"
        }
    }

    private var blockedMessage: String {
        switch camera {
        case .denied:
            return "To scan QR codes, turn on Camera for OTPeek in Settings. You can also add the account another way."
        case .restricted:
            // The person cannot turn it on for OTPeek alone, so there is no Settings button.
            return "Screen Time or a profile on this device blocks the camera. You can still add the account another way."
        default:
            return "You can add the account from a picture of the QR code, or type in its secret key."
        }
    }

    /// Scrolls so that every button can be reached with large text or in landscape.
    private var blockedContent: some View {
        GeometryReader { proxy in
            ScrollView {
                ContentUnavailableView {
                    Label(blockedTitle, systemImage: "camera")
                } description: {
                    Text(blockedMessage)
                } actions: {
                    if camera == .denied {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button("Import from Image") { otherWay = .image }
                        .buttonStyle(.bordered)
                    Button("Add Manually") { otherWay = .manual }
                        .buttonStyle(.bordered)
                }
                .frame(minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func processScannedCode(_ code: String) {
        if exportCodes.contains(code) {
            nextCodeMessage = ExportCodes.alreadyAdded
            showingNextCode = true
        } else if let message = appState.addFromUri(code) {
            errorMessage = message
            showingError = true
        } else if let more = exportCodes.add(code) {
            nextCodeMessage = more
            showingNextCode = true
        } else {
            dismiss()
        }
    }
}

// MARK: - QR Scanner Representable

struct QRScannerRepresentable: UIViewControllerRepresentable {
    @Binding var scannedCode: String?
    @Binding var isTorchOn: Bool

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let controller = QRScannerViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        uiViewController.setTorch(on: isTorchOn)
        // The controller stops after each code, so resume once an error is dismissed.
        if context.coordinator.wasScanned && scannedCode == nil { uiViewController.startScanning() }
        context.coordinator.wasScanned = scannedCode != nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator: NSObject, QRScannerDelegate {
        let parent: QRScannerRepresentable
        var wasScanned = false

        init(_ parent: QRScannerRepresentable) {
            self.parent = parent
        }

        func didScanCode(_ code: String) {
            parent.scannedCode = code
        }
    }
}

// MARK: - QR Scanner View Controller

protocol QRScannerDelegate: AnyObject {
    func didScanCode(_ code: String)
}

class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    weak var delegate: QRScannerDelegate?
    private var captureSession: AVCaptureSession?
    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        setupCamera()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startScanning()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopScanning()
    }

    private func setupCamera() {
        let session = AVCaptureSession()
        captureSession = session

        guard let videoCaptureDevice = AVCaptureDevice.default(for: .video),
              let videoInput = try? AVCaptureDeviceInput(device: videoCaptureDevice) else {
            return
        }

        if session.canAddInput(videoInput) {
            session.addInput(videoInput)
        }

        let metadataOutput = AVCaptureMetadataOutput()
        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
            metadataOutput.metadataObjectTypes = [.qr]
        }

        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.frame = view.layer.bounds
        previewLayer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(previewLayer)
        self.previewLayer = previewLayer
    }

    func startScanning() {
        DispatchQueue.global(qos: .background).async { [weak self] in
            self?.captureSession?.startRunning()
        }
    }

    func stopScanning() {
        captureSession?.stopRunning()
    }

    func setTorch(on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video),
              device.hasTorch else { return }

        try? device.lockForConfiguration()
        device.torchMode = on ? .on : .off
        device.unlockForConfiguration()
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                       didOutput metadataObjects: [AVMetadataObject],
                       from connection: AVCaptureConnection) {
        guard let metadataObject = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let stringValue = metadataObject.stringValue else { return }

        stopScanning()
        AudioServicesPlaySystemSound(SystemSoundID(kSystemSoundID_Vibrate))
        delegate?.didScanCode(stringValue)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.layer.bounds
    }
}

#Preview {
    QRScannerView()
        .environmentObject(AppState())
}
#else
// macOS placeholder
struct QRScannerView: View {
    var body: some View {
        Text("QR Scanner is not available on macOS")
    }
}
#endif
