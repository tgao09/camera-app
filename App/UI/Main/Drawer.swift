import CamCore
import SwiftUI

/// The panel from the right edge. Each package adds its rows in `MainSlots.drawerRows`, made of
/// `DrawerRow` and `DrawerToggle`.
struct Drawer: View {
    static let width = 300.0

    let model: AppModel
    let safe: CGRect
    let screen: CGRect

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MainSlots.drawerRows(model)
                DrawerRow(model: model, title: "Settings", icon: "gearshape") { model.screen.sheet = .settings }
            }
            .padding(.vertical, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: Self.width)
        .padding(.top, safe.minY)
        .padding(.bottom, screen.maxY - safe.maxY)
        .padding(.leading, 12)
        // The background reaches the edge of the screen, the rows stay clear of the Dynamic Island.
        .padding(.trailing, screen.maxX - safe.maxX)
        .background(.black.opacity(0.8))
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.translation.width > 40, abs(value.translation.height) < value.translation.width {
                model.screen.isDrawerOpen = false
            }
        })
    }
}

/// One line that opens or does something.
struct DrawerRow: View {
    let model: AppModel
    let title: String
    let icon: String
    /// A short current value at the end of the line, such as the mode.
    var value: String?
    /// For anything that changes the mode.
    var locksDuringTake = false
    let action: () -> Void

    var body: some View {
        let isLocked = locksDuringTake && model.screen.isTakeRunning
        Button {
            if isLocked {
                model.screen.refuseModeChange()
            } else {
                model.screen.isDrawerOpen = false
                action()
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 16)).frame(width: 24)
                Text(title).font(.system(size: 16))
                Spacer(minLength: 8)
                if let value {
                    Text(value).font(.system(size: 14)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
                }
            }
            .foregroundStyle(.white)
            .lineLimit(1)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isLocked ? 0.35 : 1)
    }
}

/// One line with a switch. The drawer stays open, so the effect can be seen on the picture.
struct DrawerToggle: View {
    let model: AppModel
    let title: String
    let icon: String
    @Binding var isOn: Bool
    /// A short word about the state, before the switch.
    var value: String?
    /// For everything drawn from live frames. Dimmed with an explanation while there are none.
    var usesLiveFrames = false

    var body: some View {
        if usesLiveFrames { row.needsLiveFrames(model) } else { row }
    }

    private var row: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 16)).frame(width: 24)
                Text(title).font(.system(size: 16)).lineLimit(1).minimumScaleFactor(0.85)
                if let value {
                    Spacer(minLength: 8)
                    Text(value).font(.system(size: 14)).lineLimit(1).foregroundStyle(.white.opacity(0.7))
                }
            }
            .foregroundStyle(.white)
        }
        .tint(.yellow)
        .frame(minHeight: 48)
    }
}
