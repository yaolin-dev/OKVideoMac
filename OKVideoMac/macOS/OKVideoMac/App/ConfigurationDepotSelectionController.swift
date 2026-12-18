import Combine
import Foundation
import OKVideoCore

/// One import owns one pending selection; cancelled or stale buttons cannot
/// complete a later depot in the same import.
@MainActor
final class ConfigurationDepotSelectionController: ObservableObject {
    struct Pending: Identifiable {
        let id: UUID
        let depot: ConfigurationDepot
    }
    @Published private(set) var pending: Pending?
    private var continuation: CheckedContinuation<Int, Error>?

    func choose(_ depot: ConfigurationDepot) async throws -> Int {
        try Task.checkCancellation()
        guard pending == nil else { throw AppError.configuration("已有仓库正在等待选择") }
        let id = UUID()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                self.pending = Pending(id: id, depot: depot)
            }
        }, onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id: id) }
        })
    }

    func select(_ index: Int, requestID: UUID) {
        guard let pending, pending.id == requestID,
              pending.depot.entries.contains(where: { $0.id == index && $0.url != nil }) else { return }
        let completion = continuation
        continuation = nil
        self.pending = nil
        completion?.resume(returning: index)
    }

    func cancel(id: UUID? = nil) {
        guard let pending, id == nil || pending.id == id else { return }
        let completion = continuation
        continuation = nil
        self.pending = nil
        completion?.resume(throwing: CancellationError())
    }
}
