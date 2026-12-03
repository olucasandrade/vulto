public struct ProviderPlanUsage: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let plan: String?
    public let durationMinutes: Int?
    public let remainingPercent: Double

    public init(id: String, name: String, plan: String?, durationMinutes: Int?, remainingPercent: Double) {
        self.id = id
        self.name = name
        self.plan = plan
        self.durationMinutes = durationMinutes
        self.remainingPercent = remainingPercent
    }
}

public struct ModelTokenUsage: Equatable, Sendable {
    public let input: Int
    public let output: Int

    public init(input: Int, output: Int) {
        self.input = input
        self.output = output
    }
}
