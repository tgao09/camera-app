import SwiftUI

/// What can be drawn over the picture, on top of the drawer.
struct ScopesTiles: View {
    let model: AppModel

    var body: some View {
        @Bindable var scopes = model.scopes
        DrawerTile(model: model, title: "Zebras", icon: "line.diagonal", isOn: $scopes.showsZebras, usesLiveFrames: true)
        DrawerTile(model: model, title: "Histogram", icon: "chart.bar.fill", isOn: $scopes.showsHistogram, usesLiveFrames: true)
        DrawerTile(model: model, title: "False color", icon: "circle.lefthalf.filled", isOn: $scopes.showsFalseColour,
                   usesLiveFrames: true)
        DrawerTile(model: model, title: "Grid", icon: "grid", isOn: $scopes.showsGrid)
    }
}
