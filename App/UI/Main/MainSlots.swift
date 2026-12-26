import CamCore
import SwiftUI

/// Every place on the main screen that another package fills. Replace the `EmptyView()` in your function.
@MainActor enum MainSlots {
    @ViewBuilder static func picture(_ model: AppModel) -> some View {
        CameraView(model: model).ignoresSafeArea()
    }
    @ViewBuilder static func dial(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func looksButton(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func looksSheet(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func lookEditor(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func overlays(_ model: AppModel, picture: CGRect) -> some View { EmptyView() }
    @ViewBuilder static func modes(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func library(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func photoControls(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func drawerRows(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func settingsRows(_ model: AppModel) -> some View { EmptyView() }
}
