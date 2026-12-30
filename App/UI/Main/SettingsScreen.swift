import CamCore
import SwiftUI

/// Everything that is set once and rarely. One line for each choice, and a line that has no effect right now is left out.
struct SettingsScreen: View {
    let model: AppModel
    /// RAW was picked for the first time. Holds the choice before it, while its notes are on screen.
    @State private var sourceBeforeRAW: VideoMode.Source?

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Start with") {
                Picker(selection: $settings.defaultVideoSource) {
                    ForEach(sources, id: \.self) { Text($0.title).tag($0) }
                } label: { SettingsLabel("Video format", icon: "film") }
                Picker(selection: $settings.defaultFrameRate) {
                    ForEach(FrameRate.choices, id: \.self) { Text($0.label).tag($0) }
                } label: { SettingsLabel("Frame rate", icon: "speedometer") }
                Picker(selection: $settings.defaultPhotoMode) {
                    ForEach(PhotoMode.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: { SettingsLabel("Photo format", icon: "camera") }
            }
            Section("Recording") {
                Toggle(isOn: $settings.recordsSound) { SettingsLabel("Record sound", icon: "mic") }
                OwnLogRow(model: model)
                ExternalDriveInfo(model: model)
            }
            Section {
                Toggle(isOn: $settings.makesFinishedCopies) { SettingsLabel("Export every take", icon: "film.stack") }
                if settings.makesFinishedCopies {
                    FinishPresetPicker(selection: $settings.finishPreset)
                    Toggle("Crop to the framing guide", isOn: $settings.cropsFinishedCopies)
                }
                Toggle(isOn: $settings.finishesPhotos) { SettingsLabel("Export every RAW photo", icon: "photo") }
                Picker(selection: $settings.finishedPhotoFormat) {
                    Text("HEIC, 10-bit").tag(FinishedPhotoFormat.heic)
                    Text("JPEG").tag(FinishedPhotoFormat.jpeg)
                } label: { SettingsLabel("Exported photos", icon: "doc") }
            } header: {
                Text("Automatic exports")
            } footer: {
                Text("With the look you see in the preview. The original always stays as it is.")
            }
            Section {
                BenchRow(model: model)
                SendReportButton(report: model.report, colour: .white)
                NavigationLink { CreditsScreen() } label: { SettingsLabel("Credits", icon: "heart") }
            } header: {
                Text("Help")
            } footer: {
                Text("ProCam \(AppInfo.versionText), \(AppInfo.commit)")
            }
        }
        .tint(.yellow)
        .monospacedDigit()
        .onChange(of: settings.defaultVideoSource) { old, new in
            if new == .rawOpenGate, !settings.hasReadRAWNotes { sourceBeforeRAW = old }
        }
        .rawNotes(model, asked: $sourceBeforeRAW, use: { _ in }, cancel: { model.settings.defaultVideoSource = $0 })
    }

    /// What the lens offers, plus the current choice, which a picker must always be able to show.
    private var sources: [VideoMode.Source] {
        let all: [VideoMode.Source] = [.log2, .log2OpenGate, .rawOpenGate, .ownLogOpenGate]
        let offered = Set((model.camera.snapshot.capabilities?.videoModes ?? []).map(\.source))
        return all.filter { offered.contains($0) || $0 == model.settings.defaultVideoSource }
    }
}

/// The name of a line with its symbol in front, in white: color is for what is on.
struct SettingsLabel: View {
    private let title: String
    private let icon: String

    init(_ title: String, icon: String) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        Label { Text(title).foregroundStyle(.white) } icon: { Image(systemName: icon).foregroundStyle(.white) }
    }
}

/// The licences of the outside code in the app, from `licences.json`.
private struct CreditsScreen: View {
    private struct Licence: Decodable, Identifiable {
        var name: String
        var url: String
        var licence: String
        var copyright: String
        var text: String
        var id: String { name + url }
    }

    @State private var licences: [Licence] = []

    var body: some View {
        List(licences) { item in
            DisclosureGroup {
                Text(item.text).font(.system(size: 13)).textSelection(.enabled)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.headline)
                    Text("\(item.licence). \(item.copyright)").font(.system(size: 13)).foregroundStyle(.secondary)
                    Text(item.url).font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Credits")
        .onAppear {
            guard let url = Bundle.main.url(forResource: "licences", withExtension: "json"),
                  let data = try? Data(contentsOf: url) else { return }
            licences = (try? JSONDecoder().decode([Licence].self, from: data)) ?? []
        }
    }
}
