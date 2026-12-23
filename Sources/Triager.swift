import Combine
import Foundation

/// Works through new notifications one at a time and keeps the Needs you summary current.
@MainActor
final class Triager {
    private let store: DingStore
    private var sorting = false
    private var summaryTask: Task<Void, Never>?
    private var summarized: [UUID] = []
    private var observer: AnyCancellable?

    init(store: DingStore) {
        self.store = store
    }

    func start() {
        store.onNotification = { [weak self] in self?.kick() }
        // Marking done, correcting, ignoring an app: anything that changes the list.
        observer = store.objectWillChange
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshSummary() }
        kick()
    }

    private func kick() {
        guard !sorting else { return }
        sorting = true
        Task {
            while let ding = store.nextUntriaged {
                store.setTriage(ding.id, await sort(ding))
            }
            sorting = false
            refreshSummary()
        }
    }

    private func sort(_ ding: Ding) async -> TriageResult {
        let input = ding.triageInput
        let corrections = store.corrections(for: ding)
        if let rule = TriageRules.decide(input) { return rule }
        do {
            return try await OnDeviceModel.classify(input, corrections: corrections)
        } catch {
            // Better to show it than to lose it quietly.
            debugLog("triage failed: \(type(of: error))")
            return TriageResult(label: .later, reason: "Couldn't be sorted", source: .rule)
        }
    }

    private func refreshSummary() {
        let items = store.needs
        let ids = items.map(\.ding.id)
        guard ids != summarized, !sorting else { return }
        summarized = ids
        summaryTask?.cancel()
        // One or two items speak for themselves.
        guard items.count > 2, OnDeviceModel.isAvailable else {
            if store.needsSummary != nil { store.needsSummary = nil }
            return
        }
        summaryTask = Task {
            let text = try? await OnDeviceModel.summarize(items.prefix(8).map(\.ding.triageInput))
            if !Task.isCancelled { store.needsSummary = text }
        }
    }
}
