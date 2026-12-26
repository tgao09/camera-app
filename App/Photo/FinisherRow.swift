import SwiftUI

/// Settings: what kind of file the finished photos are. Photos that are finished already stay as they are.
struct FinishedPhotoRow: View {
    let model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        Picker("Finished photos", selection: $settings.finishedPhotoFormat) {
            Text("HEIC, 10-bit").tag(FinishedPhotoFormat.heic)
            Text("JPEG").tag(FinishedPhotoFormat.jpeg)
        }
    }
}
