import SwiftUI

@main
struct ProCamApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 8) {
                Text("ProCam").font(.largeTitle.bold())
                Text(AppInfo.versionText).monospacedDigit()
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        }
    }
}
