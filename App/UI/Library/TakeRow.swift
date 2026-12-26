import AVFoundation
import CamCore
import SwiftUI
import UIKit

/// One take: a frame, its name, and one line of facts.
struct TakeRow: View {
    let take: LibraryTake
    @State private var picture: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Color.black
                if let picture {
                    Image(uiImage: picture).resizable().aspectRatio(shape(of: picture), contentMode: .fit)
                } else {
                    Image(systemName: take.drive == nil ? "film" : "externaldrive").foregroundStyle(.white.opacity(0.4))
                }
            }
            .frame(width: 112, height: 63)
            .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(take.title).font(.system(size: 16, weight: .medium)).lineLimit(1)
                Text(facts).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                if let note { Text(note).font(.system(size: 13)).foregroundStyle(.orange).lineLimit(1) }
            }
            .monospacedDigit()
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        // A renamed movie is another row, and a take that was finished again is a larger one.
        .task(id: take) { picture = await TakePictures.picture(of: take) }
    }

    /// Width by height. An anamorphic take is stretched along the sensor's width, which is always its longer side.
    private func shape(of picture: UIImage) -> CGFloat {
        let factor = take.isCleanTake ? take.plan?.playerStretch ?? 1 : 1
        let aspect = picture.size.width / max(1, picture.size.height)
        return aspect < 1 ? aspect / factor : aspect * factor
    }

    /// "0:42 · 4K 24 Log 2 · 3.7 GB · Day 250"
    private var facts: String {
        var parts: [String] = []
        if let seconds = take.result?.durationSeconds, seconds > 0 { parts.append(TakeRow.length(seconds)) }
        if take.isCleanTake, let plan = take.plan { parts.append(plan.mode.shortText) }
        if !take.isCleanTake { parts.append("Finished copy") }
        if take.bytes > 0 { parts.append(take.bytes.formatted(.byteCount(style: .file))) }
        if let drive = take.drive { parts.append("On \(drive.driveName)") }
        if let plan = take.plan, let look = plan.look { parts.append(plan.bakesLook ? "\(look.name) in the file" : look.name) }
        if take.isCleanTake, !take.copies.isEmpty { parts.append(take.copies.count == 1 ? "1 copy" : "\(take.copies.count) copies") }
        return parts.joined(separator: " · ")
    }

    private var note: String? {
        if take.drive != nil, take.result == nil || take.result?.endReason == TakeResult.driveLost {
            return "Plug the drive in to save it"
        }
        guard let result = take.result, take.isCleanTake else { return nil }
        if result.endReason == TakeEnds.notOnDrive { return "Not found on the drive" }
        if result.endReason == TakeResult.recovered { return "Recovered" }
        if !result.hasPicture { return "Damaged" }
        return result.isError ? "Broke off early" : nil
    }

    static func length(_ seconds: Double) -> String {
        let whole = Int(min(max(0, seconds), 359_999))
        let text = "\(whole % 3600 / 60):" + String(format: "%02d", whole % 60)
        return whole < 3600 ? text : "\(whole / 3600):" + String(format: "%02d:%02d", whole % 3600 / 60, whole % 60)
    }
}

/// The small pictures in the library, kept in memory until iOS needs the space.
@MainActor private enum TakePictures {
    private static let kept = NSCache<NSString, UIImage>()

    static func picture(of take: LibraryTake) async -> UIImage? {
        let key = "\(take.movie.path) \(take.bytes)" as NSString
        if let known = kept.object(forKey: key) { return known }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: take.movie))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 448, height: 448)
        // Any frame near the start does, and is much quicker than an exact one.
        generator.requestedTimeToleranceAfter = .positiveInfinity
        guard let image = try? await generator.image(at: .zero).image, !Task.isCancelled else { return nil }
        let picture = UIImage(cgImage: image)
        kept.setObject(picture, forKey: key)
        return picture
    }
}
