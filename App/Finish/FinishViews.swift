import CamCore
import SwiftUI

/// The finished copies that are still to be made. It is there only while there are any, and opens the library.
struct FinishRow: View {
    let model: AppModel

    var body: some View {
        if let text = model.finish.shortText {
            DrawerRow(model: model, title: "Finished copies", icon: "wand.and.stars", value: text) {
                if model.screen.isTakeRunning {
                    model.banner.show("The library opens after the take.")
                } else {
                    model.screen.sheet = .library
                }
            }
            .opacity(model.screen.isTakeRunning ? 0.35 : 1)
        }
    }
}

/// What the automatic copies are like. Whether there are any is a switch in the section Takes.
struct FinishSettings: View {
    let model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        FinishPresetPicker(selection: $settings.finishPreset)
            .disabled(!settings.makesFinishedCopies)
        Toggle("Crop finished copies to the framing guide", isOn: $settings.cropsFinishedCopies)
            .disabled(!settings.makesFinishedCopies)
    }
}

struct FinishPresetPicker: View {
    @Binding var selection: FinishPreset

    var body: some View {
        Picker("Finished copies", selection: $selection) {
            ForEach(FinishPreset.allCases, id: \.self) { Text("\($0.title), \($0.details)").tag($0) }
        }
    }
}

/// The queue, on top of the library.
struct FinishSection: View {
    let model: AppModel

    var body: some View {
        if !model.finish.queue.jobs.isEmpty {
            Section("Finished copies") {
                ForEach(model.finish.queue.jobs) { job in FinishJobRow(finish: model.finish, job: job) }
                    .selectionDisabled()
            }
        }
    }
}

private struct FinishJobRow: View {
    let finish: FinishModel
    let job: FinishJob

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 16, weight: .medium)).lineLimit(1)
                Text(finish.text(for: job))
                    .font(.system(size: 13))
                    .foregroundStyle(job.problem == nil ? Color.secondary : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                if finish.runningID == job.id, let progress = finish.progress {
                    ProgressView(value: progress.fraction).tint(.yellow)
                }
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if job.problem != nil {
                Button("Try again") { finish.tryAgain(job) }.frame(minHeight: MainLayout.touch)
            }
            Button("Remove", systemImage: "xmark") { finish.remove(job) }
                .labelStyle(.iconOnly)
                .frame(minWidth: MainLayout.touch, minHeight: MainLayout.touch)
        }
        // Or a tap on the row would press both buttons.
        .buttonStyle(.borderless)
    }

    /// "Beach · Day 250 · Share"
    private var title: String {
        [finish.take(of: job)?.title, job.look.name, job.preset.title].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Adds a copy by hand, with any look.
struct MakeCopyScreen: View {
    let model: AppModel
    let take: LibraryTake
    @State private var lookID: String
    @State private var preset: FinishPreset
    @State private var crops: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, take: LibraryTake) {
        self.model = model
        self.take = take
        _lookID = State(initialValue: (take.plan?.look ?? model.looks.videoLook ?? model.looks.looks.first)?.id ?? "")
        _preset = State(initialValue: model.settings.finishPreset)
        _crops = State(initialValue: model.settings.cropsFinishedCopies)
    }

    /// The take keeps its look as it was, even if it was changed or deleted since.
    private var looks: [Look] {
        let own = take.plan?.look
        return [own].compactMap { $0 } + model.looks.looks.filter { $0.id != own?.id }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let reason = model.finish.reasonAgainst(take) {
                    ContentUnavailableView("No finished copy", systemImage: "film", description: Text(reason))
                } else if looks.isEmpty {
                    ContentUnavailableView("No looks yet", systemImage: "wand.and.stars", description: Text("Import a LUT first."))
                } else {
                    form
                }
            }
            .navigationTitle("Finished copy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Make copy") {
                        if let look = looks.first(where: { $0.id == lookID }) {
                            model.finish.add(take, look: look, preset: preset, crops: crops)
                        }
                        dismiss()
                    }
                    .disabled(model.finish.reasonAgainst(take) != nil || !looks.contains { $0.id == lookID })
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var form: some View {
        Form {
            Section {
                Picker("Look", selection: $lookID) {
                    ForEach(looks) { Text($0.name).tag($0.id) }
                }
                FinishPresetPicker(selection: $preset)
                if let framing = take.plan?.framing, framing != .none {
                    Toggle("Crop to \(framing.label)", isOn: $crops)
                }
            } footer: {
                Text("The copy goes beside the take, which stays untouched. ProCam makes it while the app is open.")
            }
        }
    }
}

extension LibraryTake {
    /// Each finished copy as an item of its own, for the player and the share sheet.
    var finishedCopies: [LibraryTake] {
        copies.map {
            LibraryTake(movie: $0, isCleanTake: false, plan: plan, result: result, date: date, day: day, bytes: 0)
        }
    }

    /// "LOOK-day250-print83"
    var copyName: String {
        let name = movie.deletingPathExtension().lastPathComponent
        return name.range(of: "_LOOK-").map { String(name[name.index(after: $0.lowerBound)...]) } ?? name
    }
}
