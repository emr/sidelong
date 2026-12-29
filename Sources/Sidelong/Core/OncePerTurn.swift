import Foundation

/// Work that's asked for many times in a row, such as after each change of a module, but done once, on the main queue's next turn: then
/// it sees what changed.
@MainActor
final class OncePerTurn {
    private let work: @MainActor () -> Void
    private var isAsked = false

    init(_ work: @escaping @MainActor () -> Void) { self.work = work }

    func callAsFunction() {
        guard !isAsked else { return }
        isAsked = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.isAsked = false
                self?.work()
            }
        }
    }
}
