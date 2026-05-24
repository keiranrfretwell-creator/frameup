import Photos
import UIKit

enum PhotoSaverError: LocalizedError {
    case noLibraryAccess
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .noLibraryAccess: return "Photo library access denied."
        case .encodeFailed: return "Could not encode photo."
        }
    }
}

enum PhotoSaver {

    static func save(image: UIImage) async throws {
        try await ensureAddOnlyAccess()
        guard let data = image.jpegData(compressionQuality: 0.95) else {
            throw PhotoSaverError.encodeFailed
        }
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, data: data, options: nil)
        }
    }

    private static func ensureAddOnlyAccess() async throws {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch status {
        case .authorized, .limited:
            return
        case .notDetermined:
            let new = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            if new != .authorized && new != .limited {
                throw PhotoSaverError.noLibraryAccess
            }
        default:
            throw PhotoSaverError.noLibraryAccess
        }
    }
}
