//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import EventKit
import Foundation
import UserNotifications

// Calendar and Reminders

@MainActor
enum CalendarAccess {
    static let store = EKEventStore()

    static func request() {
        Task {
            _ = try? await store.requestFullAccessToEvents()
            _ = try? await store.requestFullAccessToReminders()
        }
    }

    static func allowed(_ type: EKEntityType) async -> Bool {
        if EKEventStore.authorizationStatus(for: type) != .fullAccess {
            _ = try? await (type == .event ? store.requestFullAccessToEvents() : store.requestFullAccessToReminders())
        }
        guard EKEventStore.authorizationStatus(for: type) == .fullAccess else {
            PrivacySettings.ask(type == .event ? .calendars : .reminders)
            return false
        }
        return true
    }
}

public struct CalendarToolProvider: ToolProvider {
    public init() {}

    public var specs: [ToolSpec] {
        [
            ToolSpec(
                name: "calendar_events",
                description:
                    "Events in the user's calendars for a span of days: title, start, end, place, calendar. Dates are local, written 2026-09-22 or 2026-09-22 15:00.",
                parametersJSONSchema:
                    #"{"type":"object","properties":{"from":{"type":"string","description":"First day, default today"},"days":{"type":"integer","description":"How many days, 1 to 60 (default 1)"}}}"#
            ),
            ToolSpec(
                name: "calendar_add_event",
                description: "Add an event to the user's calendar. Optionally name a calendar such as \"Work\" or \"Home\".",
                parametersJSONSchema:
                    #"{"type":"object","properties":{"title":{"type":"string"},"start":{"type":"string","description":"Local date and time, e.g. 2026-09-26 15:00; a date alone makes an all-day event"},"minutes":{"type":"integer","description":"Length, default 60"},"location":{"type":"string"},"notes":{"type":"string"},"calendar":{"type":"string","description":"Calendar name, e.g. Work"}},"required":["title","start"]}"#
            ),
            ToolSpec(
                name: "reminders_list",
                description: "The user's reminders that are not done yet, with their lists and due dates.",
                parametersJSONSchema: #"{"type":"object","properties":{"list":{"type":"string","description":"Only this list"}}}"#),
            ToolSpec(
                name: "reminders_add",
                description:
                    "Add a reminder to the user's default Reminders list, optionally due at a time (Reminders then alerts). Optionally name a list such as \"Shopping\".",
                parametersJSONSchema:
                    #"{"type":"object","properties":{"title":{"type":"string"},"due":{"type":"string","description":"Local date and time, e.g. 2026-09-22 18:00"},"notes":{"type":"string"},"list":{"type":"string","description":"Reminders list name, e.g. Shopping"}},"required":["title"]}"#
            ),
        ]
    }

    public func execute(_ call: ToolCall) async throws -> String {
        let args = ToolArguments(call.argumentsJSON)
        switch call.name {
        case "calendar_events":
            let from = args.string("from").flatMap(ToolDate.parse) ?? .now
            let days = min(max(args.int("days") ?? args.string("days").flatMap { Int($0) } ?? 1, 1), 60)
            return await Self.events(from: from, days: days)
        case "calendar_add_event":
            guard let title = args.string("title"), !title.isEmpty else { return toolFailure(missing: "title") }
            guard let text = args.string("start"), let start = ToolDate.parse(text) else {
                return "error: start must be a local date and time such as 2026-09-26 15:00"
            }
            let allDay = !text.contains(":")
            let minutes = max(args.int("minutes") ?? args.string("minutes").flatMap { Int($0) } ?? 60, 5)
            let place = args.string("location").flatMap { $0.isEmpty ? nil : $0 }
            return await Self.addEvent(
                title: title, start: start, minutes: minutes, allDay: allDay, place: place, notes: args.string("notes"),
                calendarName: args.string("calendar"))
        case "reminders_list":
            return await Self.reminders(list: args.string("list"))
        case "reminders_add":
            guard let title = args.string("title"), !title.isEmpty else { return toolFailure(missing: "title") }
            let due = args.string("due").flatMap(ToolDate.parse)
            if args.string("due").map({ !$0.isEmpty }) == true, due == nil {
                return "error: due must be a local date and time such as 2026-09-22 18:00"
            }
            return await Self.addReminder(title: title, due: due, notes: args.string("notes"), list: args.string("list"))
        default:
            throw ConversationError.unknownTool(call.name)
        }
    }

    // EventKit, on the main actor with the one store

    private static let noCalendar =
        "error: Mac-Olama may not read the calendar. A notification now asks the user to allow Mac-Olama in System Settings → Privacy & Security → Calendars; ask again once they have."
    private static let noReminders =
        "error: Mac-Olama may not read reminders. A notification now asks the user to allow Mac-Olama in System Settings → Privacy & Security → Reminders; ask again once they have."

    @MainActor
    private static func events(from: Date, days: Int) async -> String {
        guard await CalendarAccess.allowed(.event) else { return noCalendar }
        let start = Calendar.current.startOfDay(for: from)
        guard let end = Calendar.current.date(byAdding: .day, value: days, to: start) else { return "error: bad date" }
        let store = CalendarAccess.store
        let found = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }.prefix(100)
        var lines = [ToolDate.now, "Events from \(ToolDate.string(start, time: false)) for \(days) day(s):"]
        if found.isEmpty { lines.append("No events.") }
        for event in found {
            var line =
                event.isAllDay
                ? "\(ToolDate.string(event.startDate, time: false)), all day: \(event.title ?? "")"
                : "\(ToolDate.string(event.startDate))–\(ToolDate.string(event.endDate).prefix(16).suffix(5)): \(event.title ?? "")"
            if let place = event.location, !place.isEmpty { line += " @ \(place)" }
            line += " [\(event.calendar.title)]"
            lines.append("- " + line)
        }
        return ToolOutput.wrap(lines.joined(separator: "\n"), source: "calendar_events")
    }

    @MainActor
    private static func addEvent(title: String, start: Date, minutes: Int, allDay: Bool, place: String?, notes: String?, calendarName: String? = nil) async -> String {
        guard await CalendarAccess.allowed(.event) else { return noCalendar }
        let store = CalendarAccess.store
        let target: EKCalendar
        if let calendarName, !calendarName.isEmpty {
            let match = store.calendars(for: .event).first { $0.title.localizedCaseInsensitiveContains(calendarName) }
            guard let match else { return "error: no calendar called \"\(calendarName)\"" }
            target = match
        } else {
            guard let defaultCalendar = store.defaultCalendarForNewEvents else { return "error: the user has no calendar to add to" }
            target = defaultCalendar
        }
        let event = EKEvent(eventStore: store)
        event.calendar = target
        event.title = title
        event.isAllDay = allDay
        event.startDate = allDay ? Calendar.current.startOfDay(for: start) : start
        event.endDate = allDay ? event.startDate.addingTimeInterval(86_400) : start.addingTimeInterval(Double(minutes) * 60)
        event.location = place
        event.notes = notes
        do {
            try store.save(event, span: .thisEvent)
            return "Added “\(title)” on \(ToolDate.string(event.startDate, time: !allDay)) to the calendar \(target.title)."
        } catch {
            return "error: the calendar did not save it (\(error.localizedDescription))"
        }
    }

    private struct ReminderLine: Sendable {
        var title: String
        var list: String
        var due: Date?
    }

    @MainActor
    private static func reminders(list: String?) async -> String {
        guard await CalendarAccess.allowed(.reminder) else { return noReminders }
        let store = CalendarAccess.store
        var calendars = store.calendars(for: .reminder)
        if let list, !list.isEmpty {
            calendars = calendars.filter { $0.title.localizedCaseInsensitiveContains(list) }
            guard !calendars.isEmpty else { return "error: no Reminders list called \"\(list)\"" }
        }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars)
        // Plain values: EventKit objects stay on its queue.
        let found: [ReminderLine] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                let lines = (reminders ?? []).map { reminder in
                    ReminderLine(
                        title: reminder.title ?? "", list: reminder.calendar.title,
                        due: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) })
                }
                continuation.resume(returning: lines)
            }
        }
        var lines = [ToolDate.now, "Reminders not done yet:"]
        if found.isEmpty { lines.append("None.") }
        let sorted = found.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }.prefix(100)
        lines += sorted.map { "- \($0.title) [\($0.list)]" + ($0.due.map { ", due " + ToolDate.string($0) } ?? "") }
        return ToolOutput.wrap(lines.joined(separator: "\n"), source: "reminders_list")
    }

    @MainActor
    private static func addReminder(title: String, due: Date?, notes: String?, list: String? = nil) async -> String {
        guard await CalendarAccess.allowed(.reminder) else { return noReminders }
        let store = CalendarAccess.store
        let target: EKCalendar
        if let list, !list.isEmpty {
            let match = store.calendars(for: .reminder).first { $0.title.localizedCaseInsensitiveContains(list) }
            guard let match else { return "error: no Reminders list called \"\(list)\"" }
            target = match
        } else {
            guard let defaultList = store.defaultCalendarForNewReminders() else { return "error: the user has no Reminders list to add to" }
            target = defaultList
        }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = target
        reminder.title = title
        reminder.notes = notes
        if let due {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            reminder.addAlarm(EKAlarm(absoluteDate: due))
        }
        do {
            try store.save(reminder, commit: true)
            return "Added the reminder “\(title)” to \(target.title)" + (due.map { ", due \(ToolDate.string($0))." } ?? ".")
        } catch {
            return "error: Reminders did not save it (\(error.localizedDescription))"
        }
    }
}

// Timers

public struct TimerToolProvider: ToolProvider {
    private static let prefix = "timer-"

    public init() {}

    public var specs: [ToolSpec] {
        [
            ToolSpec(
                name: "set_timer",
                description:
                    "Remind the user with a notification after some minutes or at a local time. For \"remind me in 20 minutes\" or \"at 18:30\".",
                parametersJSONSchema:
                    #"{"type":"object","properties":{"message":{"type":"string","description":"What the notification says"},"minutes":{"type":"number","description":"In how many minutes"},"at":{"type":"string","description":"Or a local date and time, e.g. 2026-09-22 18:30"}},"required":["message"]}"#
            ),
            ToolSpec(
                name: "list_timers", description: "Timers set earlier that have not gone off yet, with their times and numbers.",
                parametersJSONSchema: #"{"type":"object","properties":{}}"#),
            ToolSpec(
                name: "cancel_timer", description: "Cancel a timer by its number from list_timers.",
                parametersJSONSchema: #"{"type":"object","properties":{"number":{"type":"integer"}},"required":["number"]}"#),
        ]
    }

    public func execute(_ call: ToolCall) async throws -> String {
        let args = ToolArguments(call.argumentsJSON)
        let center = UNUserNotificationCenter.current()
        switch call.name {
        case "set_timer":
            guard let message = args.string("message"), !message.isEmpty else { return toolFailure(missing: "message") }
            let fire: Date
            if let at = args.string("at"), !at.isEmpty {
                guard let date = ToolDate.parse(at) else { return "error: at must be a local date and time such as 2026-09-22 18:30" }
                fire = date
            } else if let minutes = args.double("minutes") {
                fire = Date.now.addingTimeInterval(minutes * 60)
            } else {
                return "error: give minutes or a time"
            }
            guard fire.timeIntervalSinceNow >= 1 else { return "error: that time has already passed; \(ToolDate.now)" }
            guard await NotificationService.shared.ensureAllowed() else {
                return
                    "error: Mac-Olama may not show notifications. System Settings → Notifications is now open: tell the user to allow Mac-Olama there and ask again."
            }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Reminder", table: "App")
            content.body = message
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: fire.timeIntervalSinceNow, repeats: false)
            do {
                try await center.add(UNNotificationRequest(identifier: Self.prefix + UUID().uuidString, content: content, trigger: trigger))
                return "The timer is set for \(ToolDate.string(fire)): “\(message)”. \(ToolDate.now)."
            } catch {
                return "error: the notification could not be scheduled (\(error.localizedDescription))"
            }
        case "list_timers":
            let timers = await Self.pending(center)
            guard !timers.isEmpty else { return "No timers are set." }
            let lines = timers.enumerated().map { "\($0.offset + 1). \(ToolDate.string($0.element.fire)): \($0.element.message)" }
            return ([ToolDate.now, "Timers not gone off yet:"] + lines).joined(separator: "\n")
        case "cancel_timer":
            guard let number = args.int("number") ?? args.string("number").flatMap({ Int($0) }) else {
                return toolFailure(missing: "number")
            }
            let timers = await Self.pending(center)
            guard timers.indices.contains(number - 1) else { return "error: there is no timer \(number); call list_timers" }
            let timer = timers[number - 1]
            center.removePendingNotificationRequests(withIdentifiers: [timer.id])
            return "Cancelled the timer for \(ToolDate.string(timer.fire)): “\(timer.message)”."
        default:
            throw ConversationError.unknownTool(call.name)
        }
    }

    private struct Timer {
        var id: String
        var fire: Date
        var message: String
    }

    private static func pending(_ center: UNUserNotificationCenter) async -> [Timer] {
        await center.pendingNotificationRequests()
            .filter { $0.identifier.hasPrefix(prefix) }
            .compactMap { request in
                guard let fire = (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate() else { return nil }
                return Timer(id: request.identifier, fire: fire, message: request.content.body)
            }
            .sorted { $0.fire < $1.fire }
    }
}
