import SwiftUI

/// False color, histogram and grid in the drawer.
struct ScopesRows: View {
    let model: AppModel

    var body: some View {
        @Bindable var scopes = model.scopes
        DrawerToggle(model: model, title: "False color", icon: "circle.lefthalf.filled", isOn: $scopes.showsFalseColour,
                     usesLiveFrames: true)
        DrawerToggle(model: model, title: "Histogram", icon: "chart.bar.fill", isOn: $scopes.showsHistogram,
                     usesLiveFrames: true)
        DrawerToggle(model: model, title: "Grid and level", icon: "grid", isOn: $scopes.showsGrid)
    }
}
