import CamCore
import SwiftUI
import UniformTypeIdentifiers

/// The file picker, "Open in ProCam", and the question what a new LUT expects. Sits on the whole screen, because
/// files also arrive while the strip is closed.
struct LUTImport: ViewModifier {
    /// Long enough for a picker, a sheet or another alert to close. iOS drops an alert that comes too early.
    private static let pause = Duration.milliseconds(700)

    let model: AppModel
    @State private var isAsking = false

    func body(content: Content) -> some View {
        @Bindable var looks = model.looks
        content
            .onOpenURL { url in
                // A sheet would cover the question.
                model.screen.sheet = nil
                model.looks.isPickingFiles = false
                add([url])
            }
            .task(id: askable?.id) {
                isAsking = false
                guard askable != nil else { return }
                try? await Task.sleep(for: Self.pause)
                if !Task.isCancelled { isAsking = true }
            }
            // Each on a view of its own: two of these on one view can get in each other's way.
            .background {
                Color.clear.fileImporter(isPresented: $looks.isPickingFiles, allowedContentTypes: Self.types,
                                         allowsMultipleSelection: true) { result in
                    switch result {
                    case .success(let urls): add(urls)
                    case .failure(let error): model.banner.show(error)
                    }
                }
            }
            .background {
                Color.clear.alert("What does this LUT expect?", isPresented: $isAsking, presenting: looks.question) { asked in
                    // The guess comes first.
                    ForEach([asked.guess] + others(than: asked.guess), id: \.self) { input in
                        Button(input.title) { answer(asked, input) }
                    }
                    Button("Don't import", role: .cancel) { answer(asked, nil) }
                } message: { asked in
                    Text("“\(asked.name)”. Going by its name, probably \(asked.guess.title). You can change it later.")
                }
            }
    }

    /// Another app may have claimed the ending .cube under a name of its own, and its files count too.
    private static let types = [UTType(importedAs: "app.procam.cube")]
        + UTType.types(tag: "cube", tagClass: .filenameExtension, conformingTo: nil)

    /// The question, unless a take runs or something else is open. Then it waits, and comes back afterwards.
    private var askable: LUTCandidate? {
        let isBusy = model.screen.isTakeRunning || model.screen.sheet != nil || model.looks.isPickingFiles
            || model.screen.panel == .lookEditor || model.report.offersReport
        return isBusy ? nil : model.looks.question
    }

    private func others(than guess: CubeInput) -> [CubeInput] {
        [CubeInput.appleLog2, .appleLog, .rec709].filter { $0 != guess }
    }

    private func add(_ urls: [URL]) { Task { await model.looks.importFiles(urls) } }

    private func answer(_ asked: LUTCandidate, _ input: CubeInput?) {
        Task { await model.looks.answer(asked, input: input) }
    }
}
