import Foundation

/// Allows session updates to supersede an asynchronous preview setup even if
/// the underlying lookup does not respond promptly to task cancellation.
@MainActor
final class PreviewSetupGate<Value> {
    private var generation = UUID()
    private var task: Task<Void, Never>?

    func start(prepare: @escaping @MainActor () async -> Value?,
               present: @escaping @MainActor (Value) -> Void) {
        task?.cancel()
        let token = UUID()
        generation = token
        task = Task { @MainActor [weak self] in
            guard let value = await prepare(), !Task.isCancelled,
                  self?.generation == token else { return }
            present(value)
        }
    }

    func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
    }
}
