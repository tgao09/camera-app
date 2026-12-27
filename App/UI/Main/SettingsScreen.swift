import CamCore
import SwiftUI

/// Everything that is set once and rarely. Other packages add rows in `MainSlots.settingsRows`.
struct SettingsScreen: View {
    let model: AppModel
    /// RAW was picked for the first time. Holds the choice before it, while its notes are on screen.
    @State private var sourceBeforeRAW: VideoMode.Source?

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Picker("Recording format", selection: $settings.defaultVideoSource) {
                    ForEach(sources, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Frame rate", selection: $settings.defaultFrameRate) {
                    ForEach(FrameRate.choices, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("Photo mode", selection: $settings.defaultPhotoMode) {
                    ForEach(PhotoMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("When the app opens")
            }
            Section("Video") {
                Toggle("Record sound", isOn: $settings.recordsSound)
                Toggle("Export every take with its preview look", isOn: $settings.makesFinishedCopies)
            }
            Section("Tools") {
                MainSlots.settingsRows(model)
                SendReportButton(report: model.report)
                NavigationLink("Credits") { CreditsScreen() }
            }
            Section {
                LabeledContent("ProCam", value: AppInfo.versionText)
                LabeledContent("Commit", value: AppInfo.commit)
            }
        }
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
