import CamCore
import SwiftUI

/// The panel with the tools, floating over the picture. Each package adds its rows in `MainSlots.drawerRows`, made of
/// `DrawerRow` and `DrawerToggle`, and its switches for the picture in `MainSlots.drawerTiles`.
struct Drawer: View {
    static let width = 320.0

    let model: AppModel

    var body: some View {
        // As high as its rows, and scrolling only where they don't fit.
        ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }.scrollIndicators(.hidden)
        }
        .frame(width: Self.width)
        .clipShape(.rect(cornerRadius: 30))
        .glassPanel(radius: 30)
        .contentShape(.rect(cornerRadius: 30))
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.translation.width > 40, abs(value.translation.height) < value.translation.width {
                model.screen.isDrawerOpen = false
            }
        })
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) { MainSlots.drawerTiles(model) }
                .padding(.bottom, 8)
            MainSlots.drawerRows(model)
            DrawerRow(model: model, title: "Settings", icon: "gearshape") { model.screen.sheet = .settings }
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }
}

/// A round switch with its name below, for what is drawn over the picture. The drawer stays open, so the effect can be seen.
struct DrawerTile: View {
    let model: AppModel
    let title: String
    let icon: String
    @Binding var isOn: Bool
    /// For everything drawn from live frames. Dimmed with an explanation while there are none.
    var usesLiveFrames = false

    var body: some View {
        if usesLiveFrames { tile.needsLiveFrames(model) } else { tile }
    }

    private var tile: some View {
        Button { isOn.toggle() } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isOn ? .black : .white)
                    .frame(width: 52, height: 52)
                    .background(isOn ? Color.yellow : Color.white.opacity(0.15), in: .circle)
                Text(title).font(.system(size: 13)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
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
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isLocked ? 0.35 : 1)
    }
}

/// One line that opens a few choices, with the current one at its end, and what that means below it if there is something to say.
struct DrawerMenu<Choices: View>: View {
    let title: String
    let icon: String
    let value: String
    var note: String?
    @ViewBuilder let choices: Choices

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Menu { choices } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon).font(.system(size: 16)).frame(width: 24)
                    Text(title).font(.system(size: 16))
                    Spacer(minLength: 8)
                    Text(value).font(.system(size: 14)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
                }
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let note {
                Text(note)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 36)
                    .padding(.bottom, 6)
            }
        }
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
        .frame(minHeight: 46)
    }
}
