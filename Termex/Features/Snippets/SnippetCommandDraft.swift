import Foundation
import Observation

/// The command text of one snippet editor, and the one request that may still replace it.
///
/// An answer is used only when the command is as it was when the request started. An edit, a save or
/// closing the editor ends the request, and the answer of an ended request is dropped even when the
/// model does not react to the cancellation.
@MainActor @Observable
final class SnippetCommandDraft {
    typealias Generator = @MainActor (String) async throws -> String

    var command: String {
        didSet {
            if command != oldValue { cancelGeneration() }
        }
    }
    private(set) var generationError: String?
    private var task: Task<Void, Never>?
    @ObservationIgnored private let generator: Generator

    var isGenerating: Bool { task != nil }

    init(
        command: String,
        generator: @escaping Generator = { try await OnDeviceAssistant.generateCommand(from: $0) }
    ) {
        self.command = command
        self.generator = generator
    }

    func generate(from description: String) {
        let request = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        cancelGeneration()
        generationError = nil
        task = Task { [weak self, generator] in
            let result: Result<String, any Error>
            do {
                result = .success(try await generator(request))
            } catch {
                result = .failure(error)
            }
            // Every way to end a request cancels its task, on the main actor like this check.
            guard !Task.isCancelled else { return }
            self?.finish(with: result)
        }
    }

    func cancelGeneration() {
        task?.cancel()
        task = nil
    }

    private func finish(with result: Result<String, any Error>) {
        task = nil
        switch result {
        case .success(let answer):
            command = answer
        case .failure(let error):
            generationError = "Couldn't generate a command. \(error.localizedDescription)"
        }
    }
}
