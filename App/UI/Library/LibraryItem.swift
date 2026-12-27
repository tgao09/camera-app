import AVFoundation
import CamCore
import SwiftUI
import UIKit

/// A photo or a take, as the library shows them side by side.
enum LibraryItem: Identifiable, Hashable, Sendable {
    case photo(SavedPhoto)
    case take(LibraryTake)

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", photos = "Photos", videos = "Videos"
        var id: Self { self }
    }

    struct Day: Identifiable, Equatable {
        var id: String      // the folder's name, "2026-12-26"
        var items: [LibraryItem]
    }

    var id: URL {
        switch self {
        case .photo(let photo): photo.id
        case .take(let take): take.id
        }
    }

    var day: String {
        switch self {
        case .photo(let photo): photo.id.deletingLastPathComponent().lastPathComponent
        case .take(let take): take.day
        }
    }

    var date: Date {
        switch self {
        case .photo(let photo): photo.sidecar.takenAt
        case .take(let take): take.date
        }
    }

    /// What the camera recorded: RAW, HEIF or Log.
    var original: URL? {
        switch self {
        case .photo(let photo): photo.original
        case .take(let take): take.drive == nil && take.isCleanTake ? take.movie : nil
        }
    }

    /// What was made from it.
    var exports: [URL] {
        switch self {
        case .photo(let photo): photo.finished.map { [$0] } ?? []
        case .take(let take): take.drive != nil ? [] : take.isCleanTake ? take.copies : [take.movie] + take.copies
        }
    }

    var title: String {
        switch self {
        case .photo(let photo): TakeName(fileName: photo.sidecar.fileName)?.stem ?? "Photo"
        case .take(let take): take.title
        }
    }

    /// Newest first. Both lists come sorted, but a day can hold photos and takes in any order.
    static func days(photos: [SavedPhoto], takes: [LibraryTake], filter: Filter) -> [Day] {
        var items: [LibraryItem] = []
        if filter != .videos { items += photos.map(LibraryItem.photo) }
        if filter != .photos { items += takes.map(LibraryItem.take) }
        return Dictionary(grouping: items, by: \.day)
            .map { Day(id: $0.key, items: $0.value.sorted { ($0.date, $0.title) > ($1.date, $1.title) }) }
            .sorted { $0.id > $1.id }
    }
}

extension LibraryTake {
    /// "0:42 · 4K 24 Log 2 LT · 3.7 GB · 1 export"
    var facts: String {
        var parts: [String] = []
        if let seconds = result?.durationSeconds, seconds > 0 { parts.append(TakeLength.text(seconds)) }
        if isCleanTake, let plan { parts.append(plan.mode.shortText) }
        if !isCleanTake { parts.append("Export") }
        if bytes > 0 { parts.append(bytes.formatted(.byteCount(style: .file))) }
        if let drive { parts.append("On \(drive.driveName)") }
        if let plan, let look = plan.look { parts.append(plan.bakesLook ? "\(look.name) in the file" : "\(look.name), preview only") }
        if isCleanTake, !copies.isEmpty { parts.append(copies.count == 1 ? "1 export" : "\(copies.count) exports") }
        return parts.joined(separator: " · ")
    }

    /// What is wrong with it, if anything.
    var warning: String? {
        if drive != nil, result == nil || result?.endReason == TakeResult.driveLost { return "Plug the drive in to save it" }
        guard let result, isCleanTake else { return nil }
        if result.endReason == TakeEnds.notOnDrive { return "Not found on the drive" }
        if result.endReason == TakeResult.recovered { return "Recovered" }
        if !result.hasPicture { return "Damaged" }
        return result.isError ? "Broke off early" : nil
    }
}

enum TakeLength {
    static func text(_ seconds: Double) -> String {
        let whole = Int(min(max(0, seconds), 359_999))
        let text = "\(whole % 3600 / 60):" + String(format: "%02d", whole % 60)
        return whole < 3600 ? text : "\(whole / 3600):" + String(format: "%02d:%02d", whole % 3600 / 60, whole % 60)
    }
}

/// One square of the library.
struct LibraryCell: View {
    let item: LibraryItem
    let isSelecting: Bool
    let isSelected: Bool
    @State private var picture: UIImage?

    var body: some View {
        Color.white.opacity(0.08)
            .aspectRatio(4.0 / 3, contentMode: .fit)
            .overlay {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFill()
                } else {
                    Image(systemName: icon).foregroundStyle(.white.opacity(0.4))
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) { label }
            .overlay(alignment: .topTrailing) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundStyle(isSelected ? Color.black : .white, isSelected ? Color.yellow : .clear)
                        .shadow(radius: 2)
                        .padding(6)
                }
            }
            .overlay { if isSelected { Rectangle().strokeBorder(.yellow, lineWidth: 3) } }
            .contentShape(Rectangle())
            .task(id: item) { picture = await LibraryPictures.picture(of: item) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var icon: String {
        switch item {
        case .photo: "photo"
        case .take(let take): take.drive == nil ? "film" : "externaldrive"
        }
    }

    private var label: some View {
        HStack(spacing: 4) {
            switch item {
            case .photo(let photo):
                Text(photo.isRAW ? "RAW" : "HEIF")
                if photo.finished != nil { Image(systemName: "wand.and.stars").accessibilityHidden(true) }
            case .take(let take):
                Image(systemName: "video.fill")
                if let seconds = take.result?.durationSeconds, seconds > 0 { Text(TakeLength.text(seconds)) }
                if !take.exportsMade.isEmpty { Image(systemName: "wand.and.stars") }
                if take.warning != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.black.opacity(0.55), in: .capsule)
        .padding(4)
    }

    private var spoken: String {
        switch item {
        case .photo(let photo): "Photo \(item.title), \(photo.sidecar.mode.title)\(photo.finished == nil ? "" : ", exported")"
        case .take(let take): "Video \(take.title), \(take.facts)\(take.warning.map { ", \($0)" } ?? "")"
        }
    }
}

private extension LibraryTake {
    var exportsMade: [URL] { isCleanTake ? copies : [movie] }
}

/// The small pictures of the library, kept in memory until iOS needs the space.
@MainActor private enum LibraryPictures {
    private static let kept = NSCache<NSString, UIImage>()

    static func picture(of item: LibraryItem) async -> UIImage? {
        switch item {
        case .photo(let photo):
            let file = photo.finished ?? photo.original, original = photo.original
            let stamp = photo.sidecar.finished?.madeAt.timeIntervalSince1970 ?? 0
            return await picture(for: "\(file.path) \(stamp)") {
                await Task.detached(priority: .utility) {
                    PhotoPictures.small(at: file, longSide: 512) ?? PhotoPictures.small(at: original, longSide: 512)
                }.value
            }
        case .take(let take):
            return await picture(for: "\(take.movie.path) \(take.bytes)") {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: take.movie))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 512, height: 512)
                // Any frame near the start does, and is much quicker than an exact one.
                generator.requestedTimeToleranceAfter = .positiveInfinity
                return try? await generator.image(at: .zero).image
            }
        }
    }

    private static func picture(for key: String, make: () async -> CGImage?) async -> UIImage? {
        if let known = kept.object(forKey: key as NSString) { return known }
        guard let image = await make(), !Task.isCancelled else { return nil }
        let picture = UIImage(cgImage: image)
        kept.setObject(picture, forKey: key as NSString)
        return picture
    }
}
