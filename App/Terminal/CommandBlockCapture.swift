import Foundation
import Observation
import VultoComplete
import VultoCore
import VultoSecrets

@MainActor
@Observable
final class CommandBlockCapture {
    private(set) var blocks: [CommandBlock] = []
    @ObservationIgnored var onCompleted: ((CommandBlock, SecretRedactor) -> Void)?

    private struct Active {
        let id: UUID
        let command: String
        let before: String
        let redactor: SecretRedactor
        let protectsOutput: Bool
    }

    @ObservationIgnored private var atPrompt = ""
    @ObservationIgnored private var active: Active?
    @ObservationIgnored private var shellLiterals: Set<String> = []

    func promptAppeared(screen: String) {
        atPrompt = screen
    }

    func includingShellSecrets(_ redactor: SecretRedactor) -> SecretRedactor {
        SecretRedactor(extraLiterals: redactor.extraLiterals + Array(shellLiterals))
    }

    func started(_ command: String, cwd: String, redactor: SecretRedactor) {
        if active != nil { completed(status: nil, screen: atPrompt) }
        shellLiterals.formUnion(SecretRedactor.exportedLiterals(in: command))
        let safe = includingShellSecrets(redactor)
        let block = CommandBlock(command: safe.redact(command), cwd: cwd)
        let protectsOutput = Self.referencesProtectedFiles(command)
        active = Active(id: block.id, command: command, before: atPrompt, redactor: safe, protectsOutput: protectsOutput)
        blocks.insert(block, at: 0)
        if blocks.count > 24 { blocks.removeLast(blocks.count - 24) }
    }

    nonisolated static func referencesProtectedFiles(_ command: String) -> Bool {
        CommandLineTokens.tokenize(command).contains { token in
            token.split(whereSeparator: { "/|;&<>()=:".contains($0) }).contains {
                SecretRedactor.isProtectedFileName(String($0))
            }
        }
    }

    func completed(status: Int?, screen: String) {
        guard let active else { return }
        self.active = nil
        guard let index = blocks.firstIndex(where: { $0.id == active.id }) else { return }
        let output = CommandBlock.output(after: active.before, through: screen, command: active.command)
        let redacted = active.protectsOutput ? SecretRedactor.placeholder : active.redactor.redact(output)
        let marker = redacted.count > 24_000 ? "[Output shortened]\n" : ""
        blocks[index].result = CommandBlock.Result(exitStatus: status, output: marker + redacted.suffix(24_000))
        atPrompt = screen
        onCompleted?(blocks[index], active.redactor)
    }
}
