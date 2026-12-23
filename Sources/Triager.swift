import Foundation

/// Works through new notifications one at a time: sorts them, then writes a one-line ask for each
/// conversation that needs you.
@MainActor
final class Triager {
    private let store: DingStore
    private var working = false

    init(store: DingStore) {
        self.store = store
    }

    func start() {
        store.onNeedsWork = { [weak self] in self?.kick() }
        kick()
    }

    private func kick() {
        guard !working else { return }
        working = true
        Task {
            while true {
                if let ding = store.nextUntriaged {
                    store.setTriage(ding.id, await sort(ding))
                } else if let item = store.nextWithoutAsk {
                    store.setAsk(item, await OnDeviceModel.ask(for: store.conversation(item)))
                } else {
                    break
                }
            }
            working = false
        }
    }

    private func sort(_ ding: Ding) async -> TriageResult {
        let input = ding.triageInput
        if let rule = TriageRules.decide(input) { return rule }
        do {
            return try await OnDeviceModel.classify(input, corrections: store.corrections(for: ding))
        } catch {
            // Better to show it than to lose it quietly.
            debugLog("triage failed: \(type(of: error))")
            return TriageResult(label: .later, reason: "Couldn't be sorted", source: .rule)
        }
    }
}
