import CamCore
import SwiftUI

/// Whether our own Log can be chosen on this phone, and why not. A row of the settings.
struct OwnLogRow: View {
    let model: AppModel

    var body: some View {
        let offer = model.settings.values.ownLogOffer
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent { Text(Self.state(of: offer)) } label: {
                SettingsLabel(VideoMode.Source.ownLogOpenGate.title, icon: "rectangle.expand.vertical")
            }
            if case .hidden(let reason) = offer {
                Text(reason.text)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 40)     // under the name, not under its symbol
            }
        }
    }

    private static func state(of offer: OwnLogOffer) -> String {
        if case .offered = offer { "Experimental" } else { "Off" }
    }
}
