import Foundation

/// The current ordinary revision carries the entire bar. No local history is
/// consulted, and malformed marked messages remain Progress for routing/counting.
public enum MessageProgress: Equatable, Sendable {
    case unavailable
    case available(ProgressSnapshot)

    public var snapshot: ProgressSnapshot? {
        guard case let .available(value) = self else { return nil }
        return value
    }

    public static func read(from message: JSONValue) -> MessageProgress? {
        guard message.objectMembers?.contains(where: { $0.key == ExactText("progress") }) == true else {
            return nil
        }
        guard let raw = message.uniqueValue(named: "progress"),
              let snapshot = ProgressSnapshot(raw) else { return .unavailable }
        return .available(snapshot)
    }
}

/// The phases with distinct colours in the Progress bar. Other stages are status text.
public enum ProgressPhase: String, Sendable {
    case specWriting = "spec_writing"
    case coding
    case review
}

public struct ProgressSnapshot: Equatable, Sendable {
    public let updatedAt: Date
    public let percent: Double
    public let stage: String
    public let note: String?
    public let blockedReason: String?
    public let plan: [String]
    public let currentStep: String?
    public let currentSteps: [String]?
    /// The labels of the steps reported done, or nil when the Server sends no list.
    public let doneSteps: [String]?
    public let visits: [ProgressVisit]

    public let legend: [String]

    fileprivate init?(_ raw: JSONValue) {
        guard progressNoteIsValid(raw.uniqueValue(named: "note")),
              let updatedAt = progressDate(raw.uniqueValue(named: "updated_at")),
              let percent = progressNumber(raw.uniqueValue(named: "percent")),
              (0...100).contains(percent),
              let stage = progressStage(raw.uniqueValue(named: "stage")),
              let entries = raw.uniqueValue(named: "segments")?.arrayValues else { return nil }
        let visits = entries.compactMap(ProgressVisit.init)
        guard visits.count == entries.count else { return nil }
        let total = visits.reduce(0) { $0 + $1.width }
        guard total.isFinite, abs(total - percent) < 0.000001 else { return nil }
        self.percent = percent
        self.stage = stage
        self.note = raw.uniqueValue(named: "note")?.stringValue?.rawValue
        self.blockedReason = raw.uniqueValue(named: "blocked")?.stringValue?.rawValue
        let planned = raw.uniqueValue(named: "plan")
        self.plan = planned?.uniqueValue(named: "steps")?.arrayValues?.compactMap { $0.stringValue?.rawValue } ?? []
        self.currentStep = planned?.uniqueValue(named: "current_step")?.stringValue?.rawValue
        self.currentSteps = planned?.uniqueValue(named: "current_steps")?.arrayValues?.compactMap { $0.stringValue?.rawValue }
        self.doneSteps = planned?.uniqueValue(named: "done_steps")?.arrayValues?.compactMap { $0.stringValue?.rawValue }
        var seen = Set<ProgressPhase>()
        let phases = visits.compactMap { visit -> ProgressPhase? in
            guard visit.width > 0, let phase = ProgressPhase(rawValue: visit.stage),
                  seen.insert(phase).inserted else { return nil }
            return phase
        }
        self.legend = phases.count > 1 ? phases.map(\.rawValue) : []
        self.visits = visits
        self.updatedAt = updatedAt
    }
}

public struct ProgressVisit: Equatable, Sendable {
    public let stage: String
    public let width: Double
    public let note: String?
    public let visitAt: Date?
    public let reportedPercent: Double?
    public let delta: Double?
    /// The plan step the Server recorded as current when this report arrived.
    /// Older reports and older Servers omit it.
    public let currentStep: String?

    fileprivate init?(_ raw: JSONValue) {
        guard progressNoteIsValid(raw.uniqueValue(named: "note")),
              let stage = progressStage(raw.uniqueValue(named: "stage")),
              let width = progressNumber(raw.uniqueValue(named: "width")),
              (0...100).contains(width) else { return nil }
        self.stage = stage
        self.width = width
        self.note = raw.uniqueValue(named: "note")?.stringValue?.rawValue
        self.visitAt = progressDate(raw.uniqueValue(named: "visit_at"))
        self.reportedPercent = progressNumber(raw.uniqueValue(named: "reported_percent"))
            .flatMap { (0...100).contains($0) ? $0 : nil }
        self.delta = progressNumber(raw.uniqueValue(named: "delta"))
            .flatMap { (-100...100).contains($0) ? $0 : nil }
        let step = raw.uniqueValue(named: "step")?.stringValue?.rawValue
        self.currentStep = step?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? step : nil
    }
}

private func progressNumber(_ raw: JSONValue?) -> Double? {
    guard case let .number(number) = raw,
          let value = Double(number.lexeme), value.isFinite else { return nil }
    return value
}

private func progressStage(_ raw: JSONValue?) -> String? {
    // A blank stage is a valid Progress message; the bar shows without a label.
    raw?.stringValue?.rawValue
}

// Made once: every published change reads every Progress message's dates.
// ISO8601DateFormatter is thread-safe.
private nonisolated(unsafe) let fractionalProgressDates: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()
private nonisolated(unsafe) let wholeSecondProgressDates: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
}()

private func progressDate(_ raw: JSONValue?) -> Date? {
    guard let text = raw?.stringValue?.rawValue else { return nil }
    return fractionalProgressDates.date(from: text) ?? wholeSecondProgressDates.date(from: text)
}

private func progressNoteIsValid(_ raw: JSONValue?) -> Bool {
    switch raw {
    case nil, .null, .string: true
    default: false
    }
}
