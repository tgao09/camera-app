import AVKit
import CamCore
import SwiftUI

/// The one screen of the camera. `MainLayout` says where everything goes, `MainSlots` what other packages put there.
struct MainScreen: View {
    let model: AppModel

    var body: some View {
        @Bindable var screen = model.screen
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let size = CGSize(width: geometry.size.width + insets.leading + insets.trailing,
                              height: geometry.size.height + insets.top + insets.bottom)
            let edges = MainLayout.Insets(left: insets.leading, right: insets.trailing, top: insets.top, bottom: insets.bottom)
            let area = MainLayout.pictureArea(screen: size, insets: edges)
            content(MainLayout(screen: size, insets: edges, picture: picture(in: area)), area: area)
                .frame(width: size.width, height: size.height)
                // From the safe area back to the corner of the screen, where the layout counts from.
                .offset(x: -insets.leading, y: -insets.top)
        }
        .ignoresSafeArea(.keyboard)
        .background(Color.black.ignoresSafeArea())
        // The histogram stands where the clock would be.
        .statusBarHidden()
        // Left to right in every language: the buttons belong to the hand that holds the phone.
        .environment(\.layoutDirection, .leftToRight)
        // Volume buttons and Camera Control. Under a sheet, the file picker, a question about a LUT, the calibration
        // or the phone test they only stop a take, so it can always be stopped.
        .onCameraCaptureEvent(isEnabled: isUncovered || screen.isTakeRunning, defaultSoundDisabled: true) { event in
            if event.phase == .ended { screen.pressRecord() }
        }
        .sheet(item: $screen.sheet) { sheet in SheetFrame(model: model, sheet: sheet) }
    }

    private var isUncovered: Bool {
        model.screen.sheet == nil && !model.looks.isPickingFiles && model.looks.question == nil && model.looks.prompt == nil
            && !model.calibration.isOpen && !model.bench.isOpen && !model.baked.showsNote
    }

    /// In points of the whole screen. The renderer reports it in points of its own view, which fills `area`.
    private func picture(in area: CGRect) -> CGRect {
        let aspect = model.camera.snapshot.mode?.aspect ?? 16.0 / 9
        let inside = model.screen.pictureRect
            ?? MainLayout.fit(aspect: area.height > area.width ? 1 / aspect : aspect, in: area.size)
        return inside.offsetBy(dx: area.minX, dy: area.minY)
    }

    private func content(_ layout: MainLayout, area: CGRect) -> some View {
        var notice = CameraNotice(model.camera.snapshot)
        // During a take the picture stays free, and a label says it instead.
        if model.screen.isTakeRunning, notice == .tooHot(isCameraOff: false) { notice = nil }
        return ZStack {
            MainSlots.picture(model).placed(area)
            if let still = model.modeFade.still {
                Image(uiImage: still.image)
                    .resizable()
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            MainSlots.overlays(model, layout: layout).allowsHitTesting(false)
            if model.calibration.isOpen {
                CalibrationScreen(model: model, layout: layout)
            } else if model.bench.isOpen {
                BenchScreen(model: model, layout: layout)
            } else {
                FocusLayer(model: model, layout: layout)
                controls(layout)
                if let notice {
                    NoticeCard(notice: notice) { model.restartCamera() }.placed(layout.card)
                } else if model.bench.isOffered, !model.screen.isTakeRunning, model.screen.panel == nil, !model.screen.isClean {
                    BenchOffer(model: model).placed(layout.card)
                } else if !model.screen.isClean {
                    bottom.placed(layout.dial, alignment: .bottom)
                }
                if !model.screen.isClean { drawer(layout) }
            }
            BannerView(banner: model.banner)
                .placed(model.screen.isDrawerOpen ? layout.banner(besideDrawer: Drawer.width + 12) : layout.banner)
        }
        .animation(.snappy(duration: 0.25), value: model.screen.isDrawerOpen)
        .animation(.easeOut(duration: 0.2), value: model.banner.message)
        .animation(.easeOut(duration: 0.2), value: model.screen.isTakeRunning)
        .animation(.easeOut(duration: 0.25), value: model.screen.isClean)
        .animation(.easeInOut(duration: 0.3), value: model.modeFade.still?.id)
    }

    @ViewBuilder private func controls(_ layout: MainLayout) -> some View {
        TakeInfo(model: model).placed(layout.info)
        RecordButton(model: model)
            .background(.black.opacity(layout.isOverPicture(layout.record) ? 0.25 : 0), in: .circle)
            .placed(layout.record)
        CleanViewButton(screen: model.screen, closeDial: { model.dial.close() }).placed(layout.cleanView)
        if !model.screen.isClean {
            LensRail(model: model, isUpright: layout.isUpright).placed(layout.lensRail)
            // What a take locks goes away for as long.
            if !model.screen.isTakeRunning {
                ModeSwitch(model: model, isUpright: layout.isUpright).placed(layout.modeSwitch)
                MainSlots.libraryButton(model).placed(layout.library)
            }
            MainSlots.looksButton(model)
                .needsLiveFrames(model)
                .needsRAWPhoto(model)
                .placed(layout.looksButton)
        }
        // The banner stands in the same place.
        if model.banner.message == nil { StatusLabels(model: model).placed(layout.status) }
        BlockedReason(model: model).placed(layout.blockedReason, alignment: layout.isUpright ? .bottom : .trailing)
    }

    /// Looks take the place of the dial while they are open, so the picture stays free.
    @ViewBuilder private var bottom: some View {
        switch model.screen.panel {
        case _ where model.photo.looksOffReason != nil: MainSlots.dial(model)
        // A look in the file can't change halfway.
        case _ where model.takes.bakedLook != nil: MainSlots.dial(model)
        case .looks: MainSlots.looksSheet(model)
        case .lookEditor: MainSlots.lookEditor(model)
        case nil: MainSlots.dial(model)
        }
    }

    @ViewBuilder private func drawer(_ layout: MainLayout) -> some View {
        if model.screen.isDrawerOpen {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.screen.isDrawerOpen = false }
                .accessibilityLabel("Close the drawer")
                .accessibilityAddTraits(.isButton)
            Drawer(model: model)
                .placed(layout.safe, alignment: layout.isUpright ? .bottomTrailing : .topTrailing)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        } else {
            GlassIconButton(icon: "slider.horizontal.3", label: "Tools and settings") { model.screen.isDrawerOpen = true }
                .placed(layout.handle)
            // Outside the safe area, where no button is. Upright there is no such place.
            if !layout.isUpright {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 12).onEnded { value in
                        if value.translation.width < -30 { model.screen.isDrawerOpen = true }
                    })
                    .placed(CGRect(x: layout.screen.maxX - 28, y: 0, width: 28, height: layout.screen.height))
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Title and Done button around what a package puts into its slot.
private struct SheetFrame: View {
    let model: AppModel
    let sheet: MainScreenModel.Sheet
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch sheet {
                case .modes: MainSlots.modes(model).narrowForm()
                case .library: MainSlots.library(model)
                case .photos: MainSlots.photos(model)
                case .settings: SettingsScreen(model: model).narrowForm()
                case .fridge: MainSlots.fridge(model).narrowForm()
                }
            }
            .tint(.yellow)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var title: String {
        switch sheet {
        case .modes: "Recording format"
        case .library: "Library"
        case .photos: "Photos"      // the viewer puts the photo's name there
        case .settings: "Settings"
        case .fridge: LookFridge.title
        }
    }
}
