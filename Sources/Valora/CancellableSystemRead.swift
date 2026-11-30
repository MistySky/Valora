import Foundation
import os

extension DispatchQueue {
    /// A cancelled task can withdraw queued work before it enters a synchronous system API.
    func readUnlessCancelled<Value: Sendable>(_ read: @escaping @Sendable () -> Value?) async -> Value? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                async {
                    let result = cancelled.withLock { $0 } ? nil : read()
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}
