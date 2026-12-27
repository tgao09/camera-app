import Foundation
import Photos

enum PhotosProblem: LocalizedError, Equatable {
    case notAllowed
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .notAllowed: "ProCam isn't allowed to add to Photos. Allow it in Settings, then try again."
        case .refused(let reason): "Photos didn't take the file: \(reason) It's still in ProCam, and Share can send it elsewhere."
        }
    }
}

/// Puts a copy of an export into Photos. ProCam may only add, and never sees what is there.
enum PhotosSaver {
    @Sendable static func save(_ movie: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw PhotosProblem.notAllowed }
        do {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: movie, options: nil)
            }
        } catch {
            throw PhotosProblem.refused(error.localizedDescription)
        }
    }
}
