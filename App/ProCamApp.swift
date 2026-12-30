import SwiftUI
import UIKit

@main
struct ProCamApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AppModel

    init() {
        Log.recordUncaughtExceptions()
        _model = State(initialValue: AppModel(environment: .current()))
    }

    var body: some Scene {
        WindowGroup {
            MainScreen(model: model)
                .overlay(alignment: .bottomLeading) { TestPartsLabel(names: model.environment.fakeParts) }
                .modifier(CrashReportOffer(report: model.report))
                .modifier(LUTImport(model: model))
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                    model.report.appWillTerminate()
                }
                .task { await model.turner.follow { model.screenHold } }
                .preferredColorScheme(.dark)
                .persistentSystemOverlays(.hidden)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in model.sceneChanged(to: phase) }
    }
}

/// Warns that a build on a real phone still runs on fakes. The Simulator always does, so it shows nothing there.
private struct TestPartsLabel: View {
    let names: [String]

    var body: some View {
        #if !targetEnvironment(simulator)
        if !names.isEmpty {
            Text("Test parts: \(names.joined(separator: ", "))")
                .font(.footnote.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.red, in: .capsule)
                .padding(8)
                .allowsHitTesting(false)
        }
        #endif
    }
}
