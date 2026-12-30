import CamCore
import SwiftUI

/// Every place on the main screen that another package fills. Replace the `EmptyView()` in your function.
/// Sizes are in `MainLayout`. Open your own place with `model.screen.panel`, `.sheet` or `.isDrawerOpen`.
@MainActor enum MainSlots {
    /// Fills the whole screen behind everything. Reports where the picture is in `model.screen.pictureRect`.
    @ViewBuilder static func picture(_ model: AppModel) -> some View {
        CameraView(model: model) { model.screen.pictureRect = $0 }
    }
    /// Bottom centre, up to 148 points high, aligned to the bottom.
    @ViewBuilder static func dial(_ model: AppModel) -> some View { DialPanel(dial: model.dial) }
    /// Round, 44 points, beside the record button.
    @ViewBuilder static func looksButton(_ model: AppModel) -> some View { LooksButton(model: model) }
    /// These two take the place of the dial while `model.screen.panel` is `.looks` or `.lookEditor`.
    @ViewBuilder static func looksSheet(_ model: AppModel) -> some View { LooksPanel(model: model) }
    @ViewBuilder static func lookEditor(_ model: AppModel) -> some View { LookEditor(model: model) }
    /// Drawn over the picture, `layout.picture`, in points of the whole screen. Gets no touches.
    /// The framing guides come first, so that they don't dim the scopes.
    @ViewBuilder static func overlays(_ model: AppModel, layout: MainLayout) -> some View {
        FramingOverlay(model: model, layout: layout)
        if !model.screen.isClean { ScopesOverlay(model: model, layout: layout) }
    }
    /// Whole screens for `model.screen.sheet`. Title and Done button are already there.
    @ViewBuilder static func modes(_ model: AppModel) -> some View { ModeSheet(model: model) }
    @ViewBuilder static func library(_ model: AppModel) -> some View { LibraryScreen(model: model) }
    /// All looks, and which of them are in the bar. The sheet `.fridge`.
    @ViewBuilder static func fridge(_ model: AppModel) -> some View { CameraFridge(model: model) }
    /// The last photos, large. The sheet `.photos`.
    @ViewBuilder static func photos(_ model: AppModel) -> some View { PhotoViewer(model: model) }
    /// Round, 44 points, beside the record button.
    @ViewBuilder static func libraryButton(_ model: AppModel) -> some View { LibraryButton(model: model) }
    /// What to do about `takes.blockedReason`, under its text beside the record button. 220 points wide.
    @ViewBuilder static func blockedActions(_ model: AppModel) -> some View { BlockedActions(model: model) }
    /// `DrawerTile`, at most four side by side.
    @ViewBuilder static func drawerTiles(_ model: AppModel) -> some View { ScopesTiles(model: model) }
    /// `DrawerRow` and `DrawerToggle`.
    @ViewBuilder static func drawerRows(_ model: AppModel) -> some View {
        DrawerRow(model: model, title: "Format", icon: "film", value: model.camera.snapshot.mode?.video?.shortText,
                  locksDuringTake: true) { model.screen.sheet = .modes }
        RecordPlaceRow(model: model)
        SteadinessRow(model: model)
        FramingRow(model: model)
        BakedLookRow(model: model)
        ZebraRows(model: model)
        FinishRow(model: model)
    }
}
