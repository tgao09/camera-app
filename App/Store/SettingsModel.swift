import CamCore
import Observation

/// The settings as the screens see them. Read and write each one by its name in `AppSettings`:
/// `model.settings.recordsSound = false`, or `$settings.recordsSound` with `@Bindable`.
@MainActor @Observable @dynamicMemberLookup final class SettingsModel {
    private(set) var values: AppSettings
    @ObservationIgnored let store: SettingsStore

    init(store: SettingsStore) {
        self.store = store
        values = store.value
        Task { [weak self] in
            // Reads the store again instead of the streamed value, which may be older than a change made here.
            for await _ in store.stream() {
                guard let self else { return }
                self.refresh()
            }
        }
    }

    subscript<Value>(dynamicMember path: WritableKeyPath<AppSettings, Value>) -> Value {
        get { values[keyPath: path] }
        set { change { $0[keyPath: path] = newValue } }
    }

    func change(_ change: (inout AppSettings) -> Void) { values = store.update(change) }

    private func refresh() {
        let latest = store.value
        if latest != values { values = latest }
    }
}
