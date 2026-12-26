import CamCore
import Foundation

/// 40 GB of pretend reserved space. It shrinks during a take and is full again 2 seconds after a refill starts.
final class FakeProStorage: ProStorageProviding {
    static let fullBytes: Int64 = 40_000_000_000
    private let broadcaster: Broadcaster<ProStorageState>

    init(remainingBytes: Int64 = fullBytes) {
        broadcaster = Broadcaster(ProStorageState(status: .ready, initialBytes: Self.fullBytes,
                                                  remainingBytes: remainingBytes))
    }

    var state: ProStorageState { broadcaster.value }
    func states() -> AsyncStream<ProStorageState> { broadcaster.stream() }

    func setStatus(_ status: ProStorageState.Status) { broadcaster.update { $0.status = status } }

    func use(bytes: Int64) {
        broadcaster.update { $0.remainingBytes = max(0, $0.remainingBytes - bytes) }
    }

    func replenish() async {
        broadcaster.update { $0.status = .busy }
        try? await Task.sleep(for: .seconds(2))
        broadcaster.update {
            $0.status = .ready
            $0.remainingBytes = Self.fullBytes
        }
    }

    @MainActor func openSettings() {}
}
