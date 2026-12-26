import CamCore
import SwiftUI

/// The switch in the drawer.
struct BakedLookRow: View {
    let model: AppModel

    var body: some View {
        if model.baked.isOffered {
            @Bindable var baked = model.baked
            let isLocked = model.screen.isTakeRunning
            let isOn = Binding { model.baked.isOn } set: { new in
                // Noted when the take began.
                if isLocked { model.banner.show("That can't change during a take.") } else { model.baked.isOn = new }
            }
            VStack(alignment: .leading, spacing: 0) {
                DrawerToggle(model: model, title: "Record the look into the file", icon: "film.stack", isOn: isOn, usesLiveFrames: true)
                    .opacity(isLocked ? 0.35 : 1)
                if model.baked.isOn, model.looks.videoLook == nil {
                    Text("Pick a look first. Without one, takes stay clean.")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                }
            }
            .alert("Record the look into the file", isPresented: $baked.showsNote) {
                Button("OK") { model.baked.noteWasRead() }
            } message: {
                Text("The look can’t be changed or removed later, because there is no clean copy.")
            }
        }
    }
}

/// A piece of film around the record button: white, with a row of dark holes.
struct FilmStripRing: View {
    private static let width = 8.0, holes = 24.0

    var body: some View {
        GeometryReader { space in
            let middle = (min(space.size.width, space.size.height) - Self.width) / 2
            let step = 2 * Double.pi * middle / Self.holes
            ZStack {
                Circle().strokeBorder(.white, lineWidth: Self.width)
                Circle()
                    .inset(by: Self.width / 2)
                    .stroke(.black, style: StrokeStyle(lineWidth: 4, dash: [step * 0.5, step * 0.5]))
            }
        }
    }
}
