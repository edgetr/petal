import Observation

/// The welcome's switch follows discovery until the person touches it. Only closing the welcome saves a choice.
@MainActor @Observable final class WelcomeAI {
    var detected: [String] = []
    private var choice: Bool?

    var enabled: Bool {
        get { choice ?? !detected.isEmpty }
        set { choice = newValue }
    }

    func providers(fallback: String) -> [String] {
        guard enabled else { return [] }
        return detected.isEmpty ? [fallback] : detected
    }
}
