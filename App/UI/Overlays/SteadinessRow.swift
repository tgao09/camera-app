import CamCore
import SwiftUI

/// Apple's stabilization for the next takes. A row of the drawer, only in modes that have it.
struct SteadinessRow: View {
    let model: AppModel

    var body: some View {
        let snapshot = model.camera.snapshot
        if snapshot.mode?.canBeSteadied == true {
            DrawerMenu(title: "Stabilization", icon: "hand.raised", value: snapshot.steadiness.title,
                       note: Self.note(for: snapshot)) {
                ForEach(Steadiness.allCases, id: \.self) { choice in
                    Toggle(choice.title, isOn: Binding { snapshot.steadiness == choice } set: { _ in pick(choice) })
                }
            }
            .opacity(model.screen.isTakeRunning ? 0.35 : 1)
        }
    }

    private func pick(_ choice: Steadiness) {
        guard !model.screen.isTakeRunning else { return model.screen.refuseModeChange() }
        model.settings.steadiness = choice
        Task { await model.camera.set(steadiness: choice) }
    }

    static func note(for snapshot: CameraSnapshot) -> String? {
        guard snapshot.steadiness != .off else { return nil }
        guard snapshot.isSteadied || snapshot.phase != .running else { return "Off for now, this format can't be steadied." }
        switch snapshot.steadiness {
        case .off: return nil
        case .standard: return "Takes out small shakes. The file shows a little less around the edges."
        case .strong:
            // The 13 mm camera has no preview made for this.
            return snapshot.stop.lens == .ultraWide13
                ? "For walking. The file shows clearly less than the screen at 13 mm."
                : "For walking. The file shows clearly less around the edges."
        }
    }
}
