//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import Foundation
import Synchronization

// SpotlightCommandProcess

enum SpotlightCommandRunStatus: Equatable {
    case running
    case finished(Int32)
    case failed(String)
}

struct SpotlightCommandRun: Identifiable, Equatable {
    let id: UUID
    let command: String
    var output = ""
    var status: SpotlightCommandRunStatus = .running
    var completedWhileHidden = false

    var isRunning: Bool { status == .running }
}

final class SpotlightCommandProcess: @unchecked Sendable {
    private let process = Process()
    private let output = Pipe()
    private let input = Pipe()
    private let state = Mutex((terminated: false, launched: false))
    private let events = DispatchQueue(label: "mac-olama.spotlight-command.events")
    private let inputQueue = DispatchQueue(label: "mac-olama.spotlight-command.input")

    init(binary: URL, arguments: [String], environment: [String: String], directory: URL) {
        process.executableURL = binary
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardOutput = output
        process.standardError = output
        process.standardInput = input
    }

    func start(onOutput: @escaping @Sendable (String) -> Void, onFinish: @escaping @Sendable (Int32) -> Void) throws {
        let reader = output.fileHandleForReading
        _ = fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK)
        reader.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let (data, eof) = Self.readAvailable(handle.fileDescriptor)
            if eof { handle.readabilityHandler = nil }
            if data.isEmpty { return }
            self.events.async { onOutput(String(decoding: data, as: UTF8.self)) }
        }
        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            reader.readabilityHandler = nil
            let (final, _) = Self.readAvailable(reader.fileDescriptor)
            self.events.async {
                if !final.isEmpty { onOutput(String(decoding: final, as: UTF8.self)) }
                onFinish(process.terminationStatus)
            }
        }
        do {
            try state.withLock { state in
                guard !state.terminated else { return }
                try process.run()
                setpgid(process.processIdentifier, process.processIdentifier)
                state.launched = true
            }
        } catch {
            reader.readabilityHandler = nil
            throw error
        }
    }

    func send(_ text: String) {
        let data = Data(text.utf8)
        let writer = input.fileHandleForWriting
        inputQueue.async { [self] in
            let running = state.withLock { !$0.terminated && $0.launched }
            guard running else { return }
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let count = write(writer.fileDescriptor, raw.baseAddress! + offset, raw.count - offset)
                    if count <= 0 { break }
                    offset += count
                }
            }
        }
    }

    func terminate() {
        let pid: pid_t? = state.withLock { state in
            state.terminated = true
            guard state.launched, process.isRunning else { return nil }
            return process.processIdentifier
        }
        guard let pid, pid > 0 else { return }
        if kill(-pid, SIGTERM) != 0 { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning, kill(-pid, SIGKILL) != 0 { process.terminate() }
        }
    }

    private static func readAvailable(_ fd: Int32) -> (data: Data, eof: Bool) {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                result.append(contentsOf: buffer[0..<count])
                continue
            }
            if count < 0, errno == EINTR { continue }
            return (result, count == 0)
        }
    }
}

// SpotlightOutputSanitizer

struct SpotlightOutputSanitizer {
    private enum EscapeState {
        case none, escape, csi, osc, oscEscape
    }

    private var escapeState: EscapeState = .none
    private var overwritesLine = false
    private(set) var output = ""

    mutating func append(_ chunk: String) -> String {
        for character in chunk {
            switch escapeState {
            case .escape:
                if character == "[" { escapeState = .csi } else if character == "]" { escapeState = .osc } else { escapeState = .none }
                continue
            case .csi:
                if character >= "@", character <= "~" { escapeState = .none }
                continue
            case .osc:
                if character == "\u{7}" { escapeState = .none } else if character == "\u{1B}" { escapeState = .oscEscape }
                continue
            case .oscEscape:
                escapeState = character == "\\" ? .none : .osc
                continue
            case .none:
                break
            }
            if character == "\u{1B}" {
                escapeState = .escape
                continue
            }
            if character == "\r" {
                overwritesLine = true
                continue
            }
            if character == "\n" {
                output.append(character)
                overwritesLine = false
                continue
            }
            if character.isNewline {
                output.append("\n")
                overwritesLine = false
                continue
            }
            guard character == "\t" || !character.unicodeScalars.allSatisfy({ $0.value < 32 || $0.value == 127 }) else { continue }
            if overwritesLine {
                if let newline = output.lastIndex(of: "\n") {
                    output.removeSubrange(output.index(after: newline)..<output.endIndex)
                } else {
                    output.removeAll()
                }
                overwritesLine = false
            }
            output.append(character)
        }
        if output.count > 200_000 {
            output = "…[earlier output truncated]\n" + String(output.suffix(190_000))
        }
        return output
    }
}

// SpotlightTerminalLauncher

enum SpotlightTerminalError: LocalizedError {
    case automation
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .automation:
            String(localized: "Allow Mac-Olama to control Terminal in Privacy & Security → Automation, then try again.", table: "System")
        case .failed(let detail):
            String(localized: "Terminal could not run the command: \(detail)", table: "System")
        }
    }
}

enum SpotlightTerminalLauncher {
    static func launch(_ command: String) async throws {
        let output = try await JXA.run(
            """
            const terminal = Application('Terminal');
            if (terminal.windows.length > 0) {
                terminal.activate();
                terminal.doScript(\(JXA.literal(command)), {in: terminal.windows[0]});
            } else {
                terminal.doScript(\(JXA.literal(command)));
                terminal.activate();
            }
            return 'ok';
            """)
        guard output.hasPrefix("ERROR:") else { return }
        if output.contains("-1743") {
            PrivacySettings.ask(.automation)
            throw SpotlightTerminalError.automation
        }
        throw SpotlightTerminalError.failed(String(output.dropFirst("ERROR:".count).prefix(300)))
    }
}
