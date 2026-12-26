import SwiftUI

@main
struct CloudBuildCheckApp: App {
    var body: some Scene {
        WindowGroup {
            ZStack {
                MetalView().ignoresSafeArea()
                Text("Cloud build works")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
            }
        }
    }
}
