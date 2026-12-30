import CamCore
import SwiftUI
import UIKit

/// The finished copies that are still to be made. It is there only while there are any, and opens the library.
struct FinishRow: View {
    let model: AppModel

    var body: some View {
        if let text = model.finish.shortText {
            DrawerRow(model: model, title: "Exports", icon: "wand.and.stars", value: text) {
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
        Toggle("Crop these exports to the framing guide", isOn: $settings.cropsFinishedCopies)
            .disabled(!settings.makesFinishedCopies)
    }
}

struct FinishPresetPicker: View {
    @Binding var selection: FinishPreset

    var body: some View {
        Picker("Format", selection: $selection) {
            ForEach(FinishPreset.graded, id: \.self) { Text("\($0.title), \($0.details)").tag($0) }
        }
    }
}

/// The queue and what it finished, on top of the library.
struct FinishSection: View {
    let model: AppModel
    let play: (LibraryTake) -> Void
    let share: (URL) -> Void

    var body: some View {
        let jobs = model.finish.queue.jobs, done = model.finish.done
        if !jobs.isEmpty || !done.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if !jobs.isEmpty {
                    Text("Exporting").font(.system(size: 15, weight: .semibold))
                    ForEach(jobs) { job in FinishJobRow(finish: model.finish, job: job) }
                }
                if !done.isEmpty {
                    Text("Finished exports").font(.system(size: 15, weight: .semibold))
                    ForEach(done) { export in FinishedExportRow(finish: model.finish, export: export, play: play, share: share) }
                }
            }
            .padding(12)
            .background(.white.opacity(0.08), in: .rect(cornerRadius: 12))
        }
    }
}

/// Where an export is, and what can be done with it.
private struct FinishedExportRow: View {
    let finish: FinishModel
    let export: FinishedExport
    let play: (LibraryTake) -> Void
    let share: (URL) -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        let problem = finish.saveProblems[export.id]
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(export.title).font(.system(size: 16, weight: .medium)).lineLimit(1)
                    Text("Files app: \(export.place)\n\(export.fileName)")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let note = export.note {
                        Text(note)
                            .font(.system(size: 13))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Button("Take off the list", systemImage: "xmark") { finish.dismiss(export) }
                    .disabled(finish.savingID == export.id)
                    .labelStyle(.iconOnly)
                    .frame(minWidth: MainLayout.touch, minHeight: MainLayout.touch)
            }
            HStack(spacing: 20) {
                Button("Play", systemImage: "play") { if let movie = finish.movie(of: export) { play(movie) } }
                Button("Share", systemImage: "square.and.arrow.up") {
                    if let movie = finish.movie(of: export) { share(movie.movie) }
                }
                photosButton
            }
            .font(.system(size: 15))
            .frame(minHeight: MainLayout.touch)
            if let problem {
                Text(problem.localizedDescription)
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if problem == .notAllowed {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .frame(minHeight: MainLayout.touch)
                }
            }
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var photosButton: some View {
        if export.isInPhotos {
            Label("In Photos", systemImage: "checkmark").foregroundStyle(.secondary)
        } else if finish.savingID == export.id {
            ProgressView()
        } else {
            Button("Save to Photos", systemImage: "photo.badge.plus") { Task { await finish.addToPhotos(export) } }
                .disabled(finish.savingID != nil)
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

/// Exports a take by hand: a graded video with any look, or a file that stays Log 2 for grading elsewhere.
struct MakeCopyScreen: View {
    private enum Kind: Hashable { case graded, log }

    let model: AppModel
    let take: LibraryTake
    @State private var kind: Kind
    @State private var look: Look?
    @State private var preset: FinishPreset
    @State private var framing: FramingGuide
    @State private var halation = 0.0
    @State private var mist = 0.0
    @State private var anamorphic = 0.0
    @State private var flareTint = 0.0
    @State private var flareHue = LookSlider.usualFlareHue
    @State private var holdsStill = false
    @State private var straighten = 0.0
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, take: LibraryTake) {
        self.model = model
        self.take = take
        // Log is what most takes are exported for, unless the take was already given a look in the library.
        _kind = State(initialValue: .log)
        _look = State(initialValue: take.plan?.look ?? model.looks.bar.first ?? model.looks.current(Look.effectsOnlyID))
        _preset = State(initialValue: model.settings.finishPreset)
        _framing = State(initialValue: model.settings.cropsFinishedCopies ? take.plan?.framing ?? .none : .none)
    }

    /// The bar, and *Effects only*, so that there is always one to choose.
    private var looks: [Look] {
        let looks = model.looks.looks(with: take.plan?.look)
        guard let plain = model.looks.current(Look.effectsOnlyID), !looks.contains(where: { $0.id == plain.id }) else { return looks }
        return looks + [plain]
    }
    /// Also the shape that an older take was framed for.
    private var crops: [FramingGuide] {
        let own = take.plan?.framing ?? .none
        return own == .none || FramingGuide.choices.contains(own) ? FramingGuide.choices : FramingGuide.choices + [own]
    }
    private var canExport: Bool { model.finish.reasonAgainst(take) == nil && (kind == .log || look != nil) }

    var body: some View {
        NavigationStack {
            Group {
                if let reason = model.finish.reasonAgainst(take) {
                    ContentUnavailableView("Nothing to export", systemImage: "film", description: Text(reason))
                } else {
                    form
                }
            }
            .navigationTitle("Export \(take.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") { export() }.disabled(!canExport)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var form: some View {
        Form {
            Section {
                Picker("Export", selection: $kind) {
                    Text("Log 2, to grade").tag(Kind.log)
                    Text("Graded video").tag(Kind.graded)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(kind == .log
                    ? "Stays Apple Log 2 without any look or LUT, as \(FinishPreset.log.details). Grade it in DaVinci Resolve like the take itself."
                    : "The look goes into the picture for good. The result is an ordinary Rec.709 video.")
            }
            if kind == .log {
                Section("Added to the Log picture") {
                    LookSliderRow(slider: .halation, value: $halation)
                    LookSliderRow(slider: .mist, value: $mist)
                    LookSliderRow(slider: .anamorphic, value: $anamorphic)
                    if anamorphic > 0 {
                        LookSliderRow(slider: .flareTint, value: $flareTint)
                        if flareTint > 0 { LookSliderRow(slider: .flareHue, value: $flareHue) }
                    }
                }
            } else {
                LookSections(looks: looks, look: $look)
                Section { FinishPresetPicker(selection: $preset) }
            }
            Section {
                Toggle("Hold still, like on a tripod", isOn: $holdsStill)
                LabeledContent("Straighten lines") {
                    HStack {
                        Slider(value: $straighten, in: 0...1)
                        Text("\(Int((straighten * 100).rounded()))").monospacedDigit().frame(width: 34, alignment: .trailing)
                    }
                }
            } footer: {
                Text("Hold still is for shots held by hand from one spot. It zooms in by up to 20%, and if the camera moves further, the movement only gets smoother. Straighten lines is for walls and horizons that a wide lens has bent outward.")
            }
            Section {
                Picker("Crop", selection: $framing) {
                    Text("Full picture").tag(FramingGuide.none)
                    ForEach(crops, id: \.self) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("The recorded take stays untouched. ProCam exports while the app is open. The file goes beside the take in the library, and from there you can save it to Photos.")
            }
        }
    }

    private func export() {
        switch kind {
        case .log:
            let effects = LookEffects(halation: halation, mist: mist, anamorphic: anamorphic,
                                      flareTint: anamorphic > 0 ? flareTint : 0, flareHue: flareHue)
            model.finish.add(take, look: .log(effects), preset: .log, framing: framing, holdsStill: holdsStill,
                             straighten: straighten)
        case .graded:
            if let look { model.finish.add(take, look: look, preset: preset, framing: framing, holdsStill: holdsStill,
                                             straighten: straighten) }
        }
        dismiss()
    }
}

extension LibraryTake {
    /// Each finished copy as an item of its own, for the player and the share sheet.
    var finishedCopies: [LibraryTake] {
        copies.map {
            LibraryTake(movie: $0, isCleanTake: false, plan: plan, result: result, date: date, day: day, bytes: 0)
        }
    }

    /// "day250-print83", or "log2-halation"
    var copyName: String {
        let name = movie.deletingPathExtension().lastPathComponent
        return name.range(of: "_LOOK-").map { String(name[$0.upperBound...]) } ?? name
    }
}
