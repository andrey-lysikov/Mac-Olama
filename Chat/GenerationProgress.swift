//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import SwiftUI

struct GenerationProgress: Equatable {
    struct Step: Equatable, Identifiable {
        let id: Int
        let messageID: UUID?
        var activity: AnswerText.Activity
        var done = false
    }

    private(set) var steps: [Step] = []
    private(set) var currentMessageID: UUID?
    private(set) var thinkingSince: Date? = .now
    private(set) var thinkingTokens = 0
    private(set) var firstThinkingToken: Date?
    private(set) var hiddenTokens = 0
    private(set) var thoughtSeconds: TimeInterval = 0
    private(set) var tokens = 0
    private var generatedCount: Int?
    private(set) var firstToken: Date?
    private(set) var answeringSince: Date?
    struct ConnectionRetry: Equatable {
        let attempt: Int
        let maximum: Int
    }
    private(set) var connectionRetry: ConnectionRetry?

    mutating func messageStarted(_ id: UUID) {
        currentMessageID = id
    }

    mutating func toolStarted(_ activity: AnswerText.Activity) {
        endThinking()
        answeringSince = nil
        connectionRetry = nil
        steps.append(Step(id: steps.count, messageID: currentMessageID, activity: activity))
    }

    mutating func connectionRetrying(attempt: Int, maximum: Int) {
        connectionRetry = ConnectionRetry(attempt: attempt, maximum: maximum)
        thinkingSince = .now
        thinkingTokens = 0
        firstThinkingToken = nil
        tokens = 0
        generatedCount = nil
        firstToken = nil
        answeringSince = nil
    }

    func steps(for messageID: UUID) -> [Step] { steps.filter { $0.messageID == messageID } }

    // Defensive fallback for a stream restored without its initial message event.
    var unplacedSteps: [Step] { steps.filter { $0.messageID == nil } }

    mutating func toolFinished(detail: String? = nil) {
        if let last = steps.indices.last {
            steps[last].done = true
            if let detail { steps[last].activity.text = detail }
        }
        thinkingSince = .now
        thinkingTokens = 0
        firstThinkingToken = nil
        tokens = 0
        generatedCount = nil
        firstToken = nil
        answeringSince = nil
    }

    mutating func token(answerStarted: Bool) {
        connectionRetry = nil
        if firstToken == nil { firstToken = .now }
        // Chunks count only until the engine's first count.
        if generatedCount == nil { tokens += 1 }
        if answerStarted {
            endThinking()
            if answeringSince == nil { answeringSince = .now }
        } else if thinkingSince != nil {
            if firstThinkingToken == nil { firstThinkingToken = .now }
            thinkingTokens += 1
            hiddenTokens += 1
        }
    }

    mutating func generated(_ count: Int) {
        generatedCount = count
        guard count > tokens else { return }
        if firstToken == nil { firstToken = .now }
        tokens = count
    }

    mutating func endThinking() {
        guard let since = thinkingSince else { return }
        thoughtSeconds += Date.now.timeIntervalSince(since)
        thinkingSince = nil
    }

    var reportedThoughtSeconds: Int? { hiddenTokens > 0 ? max(1, Int(thoughtSeconds.rounded())) : nil }
}

extension AnswerText {
    static func summary(of calls: [ToolCall], thoughtSeconds: Int?) -> String? {
        let searches = calls.filter { $0.name == "web_search" }.count
        let pages = calls.filter { $0.name == "fetch_url" }.count
        // Other tools by name, once each, in order.
        var others: [String] = []
        for call in calls where call.name != "web_search" && call.name != "fetch_url" && !others.contains(call.name) {
            others.append(call.name)
        }
        var parts: [String] = []
        if searches > 0 { parts.append(String(localized: "Searches: \(searches)", table: "Chat")) }
        if pages > 0 { parts.append(String(localized: "Pages read: \(pages)", table: "Chat")) }
        if !others.isEmpty { parts.append(String(localized: "Tools used: \(others.joined(separator: ", "))", table: "Chat")) }
        if let thoughtSeconds { parts.append(String(localized: "Thought for \(thoughtSeconds) s", table: "Chat")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func toolCalls(before index: Int, in messages: [Message]) -> [ToolCall] {
        var calls: [ToolCall] = []
        var i = index - 1
        while i >= 0, isToolStep(messages[i]) {
            if !hasToolPreamble(messages[i]) { calls = messages[i].toolCalls + calls }
            i -= 1
        }
        return calls
    }

    static func isFoldedIntoAnswer(_ index: Int, in messages: [Message]) -> Bool {
        if hasToolPreamble(messages[index]) { return false }
        var i = index + 1
        while i < messages.count, isToolStep(messages[i]) { i += 1 }
        return i < messages.count && messages[i].role == .assistant
    }

    private static func hasToolPreamble(_ message: Message) -> Bool {
        message.role == .assistant && (!AnswerText.visible(message.text).isEmpty || !AnswerText.reasoning(message.text).isEmpty)
    }

    private static func isToolStep(_ message: Message) -> Bool {
        message.role == .tool || (message.role == .assistant && !message.toolCalls.isEmpty)
    }
}

// Views

struct WindowsSpinner: View {
    var dotCount = 7
    var dotSize: CGFloat = 5
    var diameter: CGFloat = 40
    var color: Color = .accentColor
    var cycleDuration: Double = 2.0
    var stagger: Double = 0.17
    var drift: Double = 25
    var easingPower: Double = 2.6
    var startAngle: Double = 0
    var still = false

    var body: some View {
        TimelineView(.animation(paused: still)) { timeline in
            let t = still ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let driftAngle = (drift * t).truncatingRemainder(dividingBy: 360)

            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = (min(size.width, size.height) - dotSize) / 2

                for index in 0..<dotCount {
                    let u = (t - Double(index) * stagger) / cycleDuration
                    let f = u - floor(u)
                    let degrees = startAngle + driftAngle + 360 * easeInOut(f)
                    let angle = (degrees - 90) * .pi / 180
                    let x = center.x + radius * CGFloat(cos(angle))
                    let y = center.y + radius * CGFloat(sin(angle))
                    let rect = CGRect(x: x - dotSize / 2, y: y - dotSize / 2, width: dotSize, height: dotSize)
                    context.fill(Path(ellipseIn: rect), with: .color(color))
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    private func easeInOut(_ value: Double) -> Double {
        value < 0.5
            ? 0.5 * pow(2 * value, easingPower)
            : 1 - 0.5 * pow(2 * (1 - value), easingPower)
    }
}

struct GenerationProgressView: View {
    let progress: GenerationProgress
    let engineState: EngineState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Only the current activity belongs here; tool steps live on their own messages.
            if case .loading(_, let fraction) = engineState {
                HStack(spacing: 8) {
                    WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                    Text(String(localized: "Loading model… \(fraction.formatted(.percent.precision(.fractionLength(0))))", table: "Chat"))
                }
            } else if let retry = progress.connectionRetry {
                HStack(spacing: 8) {
                    WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                    Text(String(localized: "Cloud connection failed. Retry \(retry.attempt) of \(retry.maximum)…", table: "Chat"))
                }
            } else if let since = progress.thinkingSince {
                LiveLine(thinking: true, since: since, tokens: progress.tokens, firstToken: progress.firstToken)
            } else if let since = progress.answeringSince {
                // The counter continues through the answer.
                LiveLine(thinking: false, since: since, tokens: progress.tokens, firstToken: progress.firstToken)
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

struct GenerationProgressStepsView: View {
    let steps: [GenerationProgress.Step]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(steps) { step in
                HStack(spacing: 8) {
                    if step.done { Image(systemName: "checkmark").frame(width: 16) } else { WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion) }
                    // A finished step keeps its wording, without the ellipsis that says it is still running.
                    Text(step.done ? step.activity.text.replacingOccurrences(of: "…", with: "") : step.activity.text)
                        .lineLimit(2).truncationMode(.middle)
                }
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

private struct LiveLine: View {
    let thinking: Bool
    let since: Date
    let tokens: Int
    let firstToken: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(since)))
            HStack(spacing: 8) {
                WindowsSpinner(dotSize: 2.4, diameter: 16, still: reduceMotion)
                Text(text(seconds: seconds))
                    .monospacedDigit()
            }
        }
    }

    private func text(seconds: Int) -> String {
        switch (thinking, tokens > 0) {
        case (true, true): String(localized: "Thinking · \(seconds) s · Tokens: \(speed(at: .now))/s (\(tokens))", table: "Chat")
        case (true, false): String(localized: "Thinking · \(seconds) s", table: "Chat")
        case (false, true): String(localized: "Answering · \(seconds) s · Tokens: \(speed(at: .now))/s (\(tokens))", table: "Chat")
        case (false, false): String(localized: "Answering · \(seconds) s", table: "Chat")
        }
    }

    private func speed(at date: Date) -> Int {
        guard let firstToken else { return 0 }
        return Int((Double(tokens) / max(date.timeIntervalSince(firstToken), 1)).rounded())
    }
}

struct ProgressSummaryLine: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "checkmark.circle").font(.callout).foregroundStyle(.secondary).lineLimit(2)
    }
}

// Questions asked while the model is still busy

struct QueuedQuestion: Identifiable, Equatable {
    let id = UUID()
    var chatID: UUID?
    var modelID: String? = nil
    var text: String
    var images: [ImageInput]
    var documents: [DocumentInput]
    var resumingFailure = false

    var summary: String {
        guard text.isEmpty else { return text }
        var parts = documents.map(\.name)
        if !images.isEmpty { parts.append(String(localized: "Images: \(images.count)", table: "Chat")) }
        return parts.joined(separator: ", ")
    }
}

struct QueuedQuestionsView: View {
    @Environment(AppContainer.self) private var container
    let questions: [QueuedQuestion]
    var onRemove: (UUID) -> Void
    var onSendNow: (UUID) -> Void

    // A waiting question is read next to the answers, so it keeps their size (⌘+ / ⌘−).
    private var scaledText: CGFloat { container.settings.chatFontSize }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            // Ctrl+S sends the first waiting question, also from the AppKit composer.
            if let first = questions.first {
                Button(String(localized: "Send Now", table: "Chat")) { onSendNow(first.id) }
                    .keyboardShortcut("s", modifiers: .control)
                    .hidden()
                    .accessibilityIdentifier("queue.sendFirst")
            }
            ForEach(questions) { question in
                HStack(alignment: .center, spacing: 8) {
                    Spacer(minLength: 40)
                    VStack(alignment: .trailing, spacing: 3) {
                        // A waiting question is read next to the answers, so it keeps their size.
                        Text(verbatim: question.summary).lineLimit(3).font(.system(size: scaledText))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        Label(String(localized: "Queued · send now: Ctrl+S", table: "Chat"), systemImage: "clock").font(.caption2).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.secondary)
                    // Interrupts the current answer and sends this question at once.
                    Button {
                        onSendNow(question.id)
                    } label: {
                        Image(systemName: "arrow.up.circle")
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(String(localized: "Send Now", table: "Chat") + " (Ctrl+S)")
                    .accessibilityLabel(String(localized: "Send Now", table: "Chat"))
                    .accessibilityIdentifier("queue.sendNow")
                    Button {
                        onRemove(question.id)
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel(String(localized: "Remove", table: "Chat"))
                    .accessibilityIdentifier("queue.remove")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
