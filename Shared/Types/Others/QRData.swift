//
//  QRData.swift
//  XcodeAgentRemote
//
//  Created by Itsuki on 2026/12/01.
//

// TODO: - add QR code for set up server connection
/// generating QR Code: https://www.hackingwithswift.com/books/ios-swiftui/generating-and-scaling-up-a-qr-code
/// scan: https://developer.apple.com/documentation/visionkit/scanning-data-with-the-camera
/// ```
/// import SwiftUI
//import VisionKit
//
//struct QRScannerView: UIViewControllerRepresentable {
//    @Binding var scannedCode: String?
//    @Environment(\.dismiss) private var dismiss
//    
//    func makeUIViewController(context: Context) -> DataScannerViewController {
//        let scanner = DataScannerViewController(
//            recognizedDataTypes: [.barcode(symbologies: [.qr])],
//            isHighlightingEnabled: true
//        )
//        scanner.delegate = context.coordinator
//        try? scanner.startScanning()
//        return scanner
//    }
//    
//    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}
//    
//    func makeCoordinator() -> Coordinator {
//        Coordinator(self)
//    }
//    
//    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
//        let parent: QRScannerView
//        
//        init(_ parent: QRScannerView) {
//            self.parent = parent
//        }
//        
//        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
//            if case let .barcode(code) = item, let value = code.payloadStringValue {
//                parent.scannedCode = value
//                dataScanner.stopScanning()
//                parent.dismiss()
//            }
//        }
//    }
//}

/// ```
