import Foundation
import FoundationModels

/// On-device language assistance via Apple's Foundation Models framework.
/// Everything runs locally: the text that is explained and the answer stay on
/// the device, so it also works in Demo Mode, which connects to no server.
/// Entry points are hidden when the model is unavailable.
@MainActor
enum OnDeviceAssistant {
    /// Whether the system language model is ready to use on this device.
    static var isAvailable: Bool {
        switch SystemLanguageModel.default.availability {
        case .available:
            return true
        case .unavailable:
            return false
        @unknown default:
            return false
        }
    }

    /// Plain-language explanation of an SSH/SFTP error with concrete fixes.
    static func explainError(summary: String, detail: String, raw: String) async throws -> String {
        let session = LanguageModelSession(
            instructions: """
            You are a concise SSH troubleshooting assistant. Explain the error in \
            plain language and suggest concrete, safe fixes. Keep it under 120 words. \
            Do not invent server-specific details you were not given.
            """
        )
        let prompt = """
        Explain this SSH connection error and how to fix it.
        Summary: \(summary)
        Detail: \(detail)
        Technical: \(raw)
        """
        let response = try await session.respond(to: prompt)
        return response.content
    }

    /// Natural-language → a single shell command. Output is the command only;
    /// callers must always let the user review before sending.
    static func generateCommand(from description: String) async throws -> String {
        let session = LanguageModelSession(
            instructions: """
            Translate the user's request into a single shell command. Output ONLY \
            the command — no explanation, no markdown, no backticks. Prefer \
            POSIX-portable commands. Never include destructive operations unless \
            the request explicitly asks for them.
            """
        )
        let response = try await session.respond(to: description)
        return response.content
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "`", with: "")
    }
}
