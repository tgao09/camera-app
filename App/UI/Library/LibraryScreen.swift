import CamCore
import SwiftUI
import UIKit

/// All takes by day, newest first. Title and Done button come from the sheet around it.
struct LibraryScreen: View {
    let model: AppModel

    @State private var selection: Set<URL> = []
    @State private var editMode = EditMode.inactive
    @State private var played: LibraryTake?
    @State private var shared: SharedFiles?
    @State private var renamed: LibraryTake?
    @State private var newTitle = ""
    /// Empty = no question is open.
    @State private var doomed: [LibraryTake] = []
    @State private var problem: String?
    @State private var copied: LibraryTake?
    /// A take on a drive that was tapped.
    @State private var located: LibraryTake?

    private struct Day: Identifiable {
        var id: String
        var takes: [LibraryTake]
    }

    var body: some View {
        list
            .environment(\.editMode, $editMode)
            .toolbar { toolbar }
            .task { await reload() }
            .refreshable { await reload() }
            .fullScreenCover(item: $played) { TakePlayerScreen(model: model, take: $0) }
            .sheet(item: $copied) { MakeCopyScreen(model: model, take: $0) }
            .sheet(item: $shared) { ShareFiles(urls: $0.urls).ignoresSafeArea() }
            .alert("Rename", isPresented: isPresented($renamed), presenting: renamed) { take in
                TextField("Name", text: $newTitle)
                Button("Save") { rename(take) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The number, time and lens stay in front of the name.")
            }
            .alert(question, isPresented: Binding(get: { !doomed.isEmpty }, set: { if !$0 { doomed = [] } }),
                   presenting: doomed.isEmpty ? nil : doomed) { takes in
                Button("Delete", role: .destructive) { delete(takes, keepsCopies: false) }
                if takes.contains(where: { $0.isCleanTake && !$0.copies.isEmpty }) {
                    Button("Delete, but keep finished copies", role: .destructive) { delete(takes, keepsCopies: true) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { takes in
                Text(consequence(of: takes))
            }
            // The banner is under the sheet, so problems get an alert here.
            .alert("That didn’t work", isPresented: isPresented($problem)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
    }

    private func reload() async {
        await model.takes.reload()
        if let reason = model.takes.loadProblem { problem = reason }
    }

    // MARK: The list

    private var list: some View {
        List(selection: $selection) {
            FinishSection(model: model)
            ForEach(days) { day in
                Section(title(of: day.id)) {
                    ForEach(day.takes) { take in row(take) }
                }
            }
            if !model.takes.library.isEmpty {
                Section {} footer: { Text(spaceText).monospacedDigit() }
            }
        }
        .overlay {
            if model.takes.library.isEmpty {
                if model.takes.isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView("No takes yet", systemImage: "film.stack", description: Text(spaceText))
                }
            }
        }
        .alert(located?.drive?.driveName ?? "", isPresented: isPresented($located), presenting: located) { _ in
            Button("OK", role: .cancel) {}
        } message: { take in
            Text("This take isn’t on the phone. In the Files app or on a computer it is \(take.drive?.path ?? "").")
        }
    }

    private func row(_ take: LibraryTake) -> some View {
        TakeRow(take: take)
            .contentShape(Rectangle())
            // While selecting, the list handles the tap itself.
            .gesture(TapGesture().onEnded { open(take) }, isEnabled: !editMode.isEditing)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if !editMode.isEditing { open(take) } }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(take.drive == nil ? "Delete" : "Remove") { doomed = [take] }.tint(.red)
                if take.drive == nil {
                    Button("Rename") { askForName(take) }.tint(.gray)
                    Button("Share") { share([take]) }.tint(.blue)
                }
            }
            .contextMenu {
                if take.drive == nil {
                    Button("Share", systemImage: "square.and.arrow.up") { share([take]) }
                    Button("Make finished copy", systemImage: "wand.and.stars") { copied = take }
                    ForEach(take.finishedCopies) { copy in
                        Menu(copy.copyName) {
                            Button("Play", systemImage: "play") { played = copy }
                            Button("Share", systemImage: "square.and.arrow.up") { share([copy]) }
                        }
                    }
                    Button("Rename", systemImage: "pencil") { askForName(take) }
                }
                Button(take.drive == nil ? "Delete" : "Remove", systemImage: "trash", role: .destructive) { doomed = [take] }
            }
    }

    private var days: [Day] {
        var days: [Day] = []
        for take in model.takes.library {
            if days.last?.id == take.day { days[days.count - 1].takes.append(take) }
            else { days.append(Day(id: take.day, takes: [take])) }
        }
        return days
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
        let used = "\(size(model.takes.totalBytes)) in takes"
        return model.takes.freeBytes.map { "\(used), \(size($0)) free on the phone" } ?? used
    }

    private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    // MARK: Buttons

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(editMode.isEditing ? "Cancel" : "Select") {
                withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                selection = []
            }
            .disabled(model.takes.library.isEmpty)
        }
        if editMode.isEditing {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Share", systemImage: "square.and.arrow.up") { share(selected) }
                    .disabled(selected.isEmpty || selected.contains { $0.drive != nil })
                Spacer()
                Text(selected.isEmpty ? "Select takes" : "\(selected.count) selected").monospacedDigit()
                Spacer()
                Button("Delete", systemImage: "trash") { doomed = selected }.disabled(selected.isEmpty)
            }
        }
    }

    private var selected: [LibraryTake] { model.takes.library.filter { selection.contains($0.id) } }

    private var question: String { doomed.count == 1 ? "Delete “\(doomed[0].title)”?" : "Delete \(doomed.count) takes?" }

    private func isPresented<Value: Sendable>(_ item: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    /// The app has no lasting right to read a drive, so a take there is only located.
    private func open(_ take: LibraryTake) {
        if take.drive == nil { played = take } else { located = take }
    }

    private func consequence(of takes: [LibraryTake]) -> String {
        let onPhone = takes.filter { $0.drive == nil }
        let frees = "This frees \(size(onPhone.reduce(0) { $0 + $1.bytes })) and can’t be undone."
        let stays = "Movies on a drive stay there. Only their entries and details are removed."
        if onPhone.isEmpty { return stays }
        return onPhone.count == takes.count ? frees : "\(frees) \(stays)"
    }

    private func share(_ takes: [LibraryTake]) { shared = SharedFiles(urls: takes.map(\.movie)) }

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

    private func delete(_ takes: [LibraryTake], keepsCopies: Bool) {
        Task {
            do { try await model.takes.delete(takes, keepsCopies: keepsCopies) } catch { show(error) }
            selection = []
            editMode = .inactive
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
