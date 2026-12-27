import CamCore
import SwiftUI
import UIKit

/// Photos and videos together by day, newest first. Title and Done button come from the sheet around it.
struct LibraryScreen: View {
    let model: AppModel

    @State private var filter = LibraryItem.Filter.all
    @State private var isSelecting = false
    @State private var selection: Set<URL> = []
    @State private var showsPhoto = false
    @State private var played: LibraryTake?
    @State private var shared: SharedFiles?
    @State private var renamed: LibraryTake?
    @State private var newTitle = ""
    /// Empty = no question is open.
    @State private var doomed: [LibraryItem] = []
    @State private var problem: String?
    @State private var exported: LibraryTake?
    /// A take on a drive that was tapped.
    @State private var located: LibraryTake?

    var body: some View {
        let days = LibraryItem.days(photos: model.photo.photos, takes: model.takes.library, filter: filter)
        grid(days)
            .overlay { if days.isEmpty { empty } }
            .toolbar { toolbar(days) }
            .task { await reload() }
            .refreshable { await reload() }
            // A screen of its own: pushed, the swipe to the next photo would compete with the one back.
            .fullScreenCover(isPresented: $showsPhoto) {
                NavigationStack {
                    PhotoViewer(model: model)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsPhoto = false } } }
                }
                .preferredColorScheme(.dark)
            }
            .fullScreenCover(item: $played) { TakePlayerScreen(model: model, take: $0) }
            .sheet(item: $exported) { MakeCopyScreen(model: model, take: $0) }
            .sheet(item: $shared) { ShareFiles(urls: $0.urls).ignoresSafeArea() }
            .alert("Rename", isPresented: isPresented($renamed), presenting: renamed) { take in
                TextField("Name", text: $newTitle)
                Button("Save") { rename(take) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The number, time and lens stay in front of the name.")
            }
            .alert(question, isPresented: Binding(get: { !doomed.isEmpty }, set: { if !$0 { doomed = [] } }),
                   presenting: doomed.isEmpty ? nil : doomed) { items in
                Button("Delete", role: .destructive) { delete(items, keepsCopies: false) }
                if items.contains(where: { if case .take(let take) = $0 { take.isCleanTake && !take.copies.isEmpty } else { false } }) {
                    Button("Delete, but keep exported videos", role: .destructive) { delete(items, keepsCopies: true) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { items in
                Text(consequence(of: items))
            }
            // The banner is under the sheet, so problems get an alert here.
            .alert("That didn’t work", isPresented: isPresented($problem)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
            .background {
                Color.clear.alert(located?.drive?.driveName ?? "", isPresented: isPresented($located), presenting: located) { _ in
                    Button("OK", role: .cancel) {}
                } message: { take in
                    Text("This take isn’t on the phone. In the Files app or on a computer it is \(take.drive?.path ?? "").")
                }
            }
    }

    private func reload() async {
        await model.photo.refresh()
        await model.takes.reload()
        if let reason = model.takes.loadProblem { problem = reason }
    }

    // MARK: The grid

    private func grid(_ days: [LibraryItem.Day]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                Picker("Show", selection: $filter) {
                    ForEach(LibraryItem.Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                FinishSection(model: model, play: { played = $0 }, share: { shared = SharedFiles(urls: [$0]) })
                ForEach(days) { day in
                    Text(title(of: day.id)).font(.system(size: 15, weight: .semibold)).padding(.top, 8)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 220), spacing: 3)], spacing: 3) {
                        ForEach(day.items) { cell($0) }
                    }
                }
                if !days.isEmpty {
                    Text(spaceText).font(.system(size: 13)).foregroundStyle(.secondary).monospacedDigit().padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private var empty: some View {
        Group {
            if model.takes.isLoading {
                ProgressView()
            } else {
                ContentUnavailableView(filter == .videos ? "No videos yet" : filter == .photos ? "No photos yet" : "Nothing here yet",
                                       systemImage: "photo.on.rectangle.angled", description: Text(spaceText))
            }
        }
        .allowsHitTesting(false)
    }

    private func cell(_ item: LibraryItem) -> some View {
        Button { tapped(item) } label: {
            LibraryCell(item: item, isSelecting: isSelecting, isSelected: selection.contains(item.id))
        }
        .buttonStyle(.plain)
        .contextMenu { if !isSelecting { menu(item) } }
    }

    private func tapped(_ item: LibraryItem) {
        guard !isSelecting else {
            if selection.remove(item.id) == nil { selection.insert(item.id) }
            return
        }
        switch item {
        case .photo(let photo):
            model.photo.viewedID = photo.id
            showsPhoto = true
        // The app has no lasting right to read a drive, so a take there is only located.
        case .take(let take):
            if take.drive == nil { played = take } else { located = take }
        }
    }

    @ViewBuilder private func menu(_ item: LibraryItem) -> some View {
        if let original = item.original {
            Button("Share original", systemImage: "square.and.arrow.up") { shared = SharedFiles(urls: [original]) }
        }
        if !item.exports.isEmpty {
            Button(item.exports.count == 1 ? "Share export" : "Share exports", systemImage: "wand.and.stars") {
                shared = SharedFiles(urls: item.exports)
            }
        }
        if case .take(let take) = item, take.drive == nil {
            Button("Export…", systemImage: "square.and.arrow.down.on.square") { exported = take }
            ForEach(take.finishedCopies) { copy in
                Button("Play \(copy.copyName)", systemImage: "play") { played = copy }
            }
            Button("Rename", systemImage: "pencil") { askForName(take) }
        }
        Button("Select", systemImage: "checkmark.circle") {
            isSelecting = true
            selection = [item.id]
        }
        Button("Delete", systemImage: "trash", role: .destructive) { doomed = [item] }
    }

    /// "Saturday, December 26, 2026" for a folder called 2026-12-26, and the folder's name for any other.
    private func title(of day: String) -> String {
        guard let date = try? Date(day, strategy: .iso8601.year().month().day()) else { return day }
        // The folder means a day and no moment, so it is read and written in the same time zone.
        var style = Date.FormatStyle(date: .complete, time: .omitted)
        style.timeZone = .gmt
        return date.formatted(style)
    }

    private var spaceText: String {
        let used = "\(size(model.takes.totalBytes)) in videos"
        return model.takes.freeBytes.map { "\(used), \(size($0)) free on the phone" } ?? used
    }

    private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    // MARK: Buttons

    @ToolbarContentBuilder private func toolbar(_ days: [LibraryItem.Day]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button(isSelecting ? "Cancel" : "Select") { endSelecting(!isSelecting) }
                .disabled(days.isEmpty && !isSelecting)
            if isSelecting {
                Button("Select all") { selection = Set(days.flatMap(\.items).map(\.id)) }
            }
        }
        if isSelecting {
            let items = days.flatMap(\.items).filter { selection.contains($0.id) }
            let originals = items.compactMap(\.original), exports = items.flatMap(\.exports)
            ToolbarItemGroup(placement: .bottomBar) {
                Menu("Share", systemImage: "square.and.arrow.up") {
                    Button("Originals, \(originals.count)") { shared = SharedFiles(urls: originals) }.disabled(originals.isEmpty)
                    Button("Exports, \(exports.count)") { shared = SharedFiles(urls: exports) }.disabled(exports.isEmpty)
                }
                .disabled(originals.isEmpty && exports.isEmpty)
                Spacer()
                Text(items.isEmpty ? "Tap what you want" : "\(items.count) selected").monospacedDigit()
                Spacer()
                Button("Delete", systemImage: "trash") { doomed = items }.disabled(items.isEmpty)
            }
        }
    }

    private func endSelecting(_ isOn: Bool) {
        isSelecting = isOn
        selection = []
    }

    private var question: String {
        doomed.count == 1 ? "Delete “\(doomed[0].title)”?" : "Delete \(doomed.count) items?"
    }

    private func isPresented<Value: Sendable>(_ item: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func consequence(of items: [LibraryItem]) -> String {
        let takes = items.compactMap { if case .take(let take) = $0 { take } else { nil } }
        let onDrive = takes.filter { $0.drive != nil }
        let bytes = takes.filter { $0.drive == nil }.reduce(0) { $0 + $1.bytes }
        var text = "Originals and exports are deleted from the phone for good."
        if bytes > 0 { text += " The videos free \(size(bytes))." }
        if !onDrive.isEmpty { text += " Movies on a drive stay there. Only their entries and details are removed." }
        return text
    }

    private func askForName(_ take: LibraryTake) {
        newTitle = TakeTitle.title(of: take.movie.lastPathComponent)
        renamed = take
    }

    private func rename(_ take: LibraryTake) {
        let title = newTitle
        Task {
            do { try await model.takes.rename(take, to: title) } catch { show(error) }
        }
    }

    private func delete(_ items: [LibraryItem], keepsCopies: Bool) {
        Task {
            let takes = items.compactMap { if case .take(let take) = $0 { take } else { nil } }
            for case .photo(let photo) in items { await model.photo.delete(photo) }
            if let reason = model.photo.viewerProblem {
                model.photo.viewerProblem = nil
                problem = reason
            }
            if !takes.isEmpty {
                do { try await model.takes.delete(takes, keepsCopies: keepsCopies) } catch { show(error) }
            }
            endSelecting(false)
        }
    }

    private func show(_ error: any Error) {
        Log.error(.files, "library action failed", ["error": "\(error)"])
        problem = error.localizedDescription
    }
}

private struct SharedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

private struct ShareFiles: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
