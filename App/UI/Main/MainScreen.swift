import SwiftUI

/// A stand-in that shows the app is alive. WP-21 replaces it with the real screen.
struct MainScreen: View {
    let model: AppModel

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MainSlots.picture(model)
            VStack(spacing: 8) {
                Text("ProCam").font(.largeTitle.bold())
                Text(AppInfo.versionText)
                if let readout = model.camera.snapshot.readout {
                    Text("\(model.camera.snapshot.stop.rawValue) mm, f/\(readout.aperture.formatted()), ISO \(readout.iso.formatted())")
                }
            }
            .monospacedDigit()
            .foregroundStyle(.white)
        }
    }
}
