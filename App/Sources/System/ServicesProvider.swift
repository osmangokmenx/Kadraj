import AppKit
import KadrajCore

/// Entries in the Services menu of other apps.
final class ServicesProvider: NSObject {
    @objc func annotateImage(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let (image, scale) = AppController.clipboardImage(pasteboard) else {
            error.pointee = String(localized: "The selection has no image.") as NSString
            return
        }
        AppController.shared.windows.showEditor(image: SendableImage(image), scale: scale, name: String(localized: "Image"))
    }

    @objc func recognizeText(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let (image, _) = AppController.clipboardImage(pasteboard) else {
            error.pointee = String(localized: "The selection has no image.") as NSString
            return
        }
        Task { do { try await AppController.shared.capture.recognize(SendableImage(image)) } catch { Feedback.showError(error) } }
    }
}
