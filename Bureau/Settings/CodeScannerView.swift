import AVFoundation
import SwiftUI
import VisionKit

/// Scans a setup link's QR code with the camera, and closes at the first one.
struct CodeScannerView: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var access: Bool?

    /// Not in the simulator, nor on a device with no camera.
    static var isSupported: Bool { DataScannerViewController.isSupported }

    var body: some View {
        NavigationStack {
            Group {
                switch access {
                case true?:
                    Scanner(found: { text in
                        dismiss()
                        found(text)
                    }, failed: { access = false })
                    .ignoresSafeArea(edges: .bottom)
                case false?:
                    ContentUnavailableView {
                        Label("Bureau can’t use the camera", systemImage: "camera")
                    } description: {
                        Text("Another app may be using it, or it isn’t allowed in Settings. You can paste the setup link instead.")
                    } actions: {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }
                    }
                case nil: Color.clear
                }
            }
            .navigationTitle("Scan Setup Code").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } } }
        }
        .task { access = await AVCaptureDevice.requestAccess(for: .video) }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    let failed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found, failed: failed) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        guard !context.coordinator.isDone, !scanner.isScanning else { return }
        do { try scanner.startScanning() } catch {
            // Not while the view is updating.
            Task { failed() }
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let found: (String) -> Void
        private let failed: () -> Void
        private(set) var isDone = false

        init(found: @escaping (String) -> Void, failed: @escaping () -> Void) {
            self.found = found
            self.failed = failed
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) { failed() }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            // Passing over other codes in view: only a setup link is worth stopping for.
            let link = items.lazy.compactMap { item in
                if case .barcode(let code) = item { code.payloadStringValue } else { nil }
            }.first { $0.lowercased().hasPrefix("bureau://") }
            guard !isDone, let link else { return }
            isDone = true
            scanner.stopScanning()
            found(link)
        }
    }
}
