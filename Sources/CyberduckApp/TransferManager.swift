import Foundation
import DuckCore

enum TransferDirection {
    case download, upload
    /// Between folders or connections on the server side: no local file to show.
    case copy, move
}

enum TransferState: Equatable {
    case queued, running, finished, failed(String), cancelled

    var isActive: Bool { self == .queued || self == .running }
}

@MainActor
final class TransferItem: ObservableObject, Identifiable {
    let id = UUID()
    let name: String
    let direction: TransferDirection
    let totalBytes: Int64?
    let localURL: URL?
    /// Remote folder an upload goes to, used to refresh the listing afterwards.
    var uploadTargetID: String?
    @Published var transferred: Int64 = 0
    @Published var state: TransferState = .queued
    fileprivate var work: (() async throws -> Void)?
    fileprivate var task: Task<Void, Never>?
    fileprivate var waiters: [CheckedContinuation<Void, Error>] = []
    private var lastUpdate = Date.distantPast

    init(name: String, direction: TransferDirection, totalBytes: Int64?, localURL: URL?) {
        self.name = name
        self.direction = direction
        self.totalBytes = totalBytes
        self.localURL = localURL
    }

    var fraction: Double? {
        guard let total = totalBytes, total > 0 else { return nil }
        return min(1, Double(transferred) / Double(total))
    }

    /// Thread-safe, throttled progress callback for the file systems.
    nonisolated func progressHandler() -> ProgressHandler {
        { [weak self] bytes in
            Task { @MainActor in
                guard let self else { return }
                let now = Date()
                if now.timeIntervalSince(self.lastUpdate) > 0.1 || bytes == self.totalBytes {
                    self.lastUpdate = now
                    self.transferred = bytes
                }
            }
        }
    }

    func cancel() {
        if state == .queued { state = .cancelled }
        task?.cancel()
    }
}

/// Runs a limited number of transfers at once for one browser tab.
@MainActor
final class TransferManager: ObservableObject {
    @Published private(set) var items: [TransferItem] = []
    var onFinished: ((TransferItem) -> Void)?

    var activeCount: Int { items.filter { $0.state.isActive }.count }

    func enqueue(_ item: TransferItem, work: @escaping () async throws -> Void) {
        item.work = work
        items.insert(item, at: 0)
        pump()
    }

    private func pump() {
        let limit = max(1, AppServices.shared.preferences.concurrentTransfers)
        var running = items.filter { $0.state == .running }.count
        for item in items.reversed() where item.state == .queued && running < limit {
            running += 1
            objectWillChange.send()
            item.state = .running
            let work = item.work
            item.task = Task { [weak self] in
                do {
                    try await work?()
                    item.transferred = item.totalBytes ?? item.transferred
                    item.state = .finished
                } catch is CancellationError {
                    item.state = .cancelled
                } catch DuckError.cancelled {
                    item.state = .cancelled
                } catch {
                    item.state = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
                }
                if item.state == .cancelled, item.direction == .download {
                    if let url = item.localURL { try? FileManager.default.removeItem(at: url) }
                }
                item.work = nil
                let waiters = item.waiters
                item.waiters = []
                for waiter in waiters {
                    switch item.state {
                    case .finished: waiter.resume()
                    case .failed(let message): waiter.resume(throwing: DuckError.protocolError(message))
                    default: waiter.resume(throwing: CancellationError())
                    }
                }
                // The counts shown in the panel and on the toolbar badge are worked out from the states.
                self?.objectWillChange.send()
                self?.onFinished?(item)
                self?.pump()
            }
        }
    }

    /// Enqueues a transfer and waits until it has finished (used by drag and drop to Finder).
    func run(_ item: TransferItem, work: @escaping () async throws -> Void) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                item.waiters.append(cont)
                enqueue(item, work: work)
            }
        } onCancel: {
            Task { @MainActor in item.cancel() }
        }
    }

    func cancelAll() {
        items.forEach { $0.cancel() }
    }

    func clearFinished() {
        items.removeAll { !$0.state.isActive }
    }
}
