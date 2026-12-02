//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Foundation

enum GigaChatEngine {
    static func stream(
        _ endpoint: RemoteEndpoint, token: String?, request: GenerationRequest,
        into continuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation,
        onUsage: (@Sendable (GenerationUsage) async -> Void)?
    ) async throws {
        var body: [String: Any] = [
            "model": endpoint.model,
            "messages": messages(request.messages),
            "stream": true,
        ]
        if !request.tools.isEmpty {
            body["functions"] = request.tools.map { tool in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": jsonObject(tool.parametersJSONSchema),
                ]
            }
        }
        if let temperature = request.sampling.temperature { body["temperature"] = temperature }
        if let topP = request.sampling.topP { body["top_p"] = topP }
        if let limit = request.sampling.maxTokens {
            body["max_tokens"] = min(limit, endpoint.maximumOutputTokens ?? Int.max)
        }
        if let penalty = request.sampling.repetitionPenalty { body["repetition_penalty"] = penalty }

        var urlRequest = URLRequest(url: endpoint.baseURL.appending(path: "v1/chat/completions"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 120
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let token { urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        endpoint.headers?.forEach { urlRequest.setValue($0.value, forHTTPHeaderField: $0.key) }
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await NetworkSession.shared.bytes(for: urlRequest)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            var data = Data()
            for try await byte in bytes.prefix(8192) { data.append(byte) }
            throw RemoteError.http(http.statusCode, errorMessage(data))
        }

        var calls: [ToolCall] = []
        var usage: GenerationUsage?
        var finish: FinishReason = .stop
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            let data = Data(payload.utf8)
            guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let error = event["error"] {
                throw RemoteError.http(500, errorText(error) ?? "GigaChat response failed")
            }
            if let rawUsage = event["usage"] as? [String: Any] {
                usage = GenerationUsage(
                    promptTokens: int(rawUsage["prompt_tokens"]), completionTokens: int(rawUsage["completion_tokens"]),
                    cachedTokens: int(rawUsage["precached_prompt_tokens"]), tokensPerSecond: 0)
            }
            guard let choice = (event["choices"] as? [[String: Any]])?.first else { continue }
            let delta = (choice["delta"] as? [String: Any]) ?? (choice["message"] as? [String: Any]) ?? [:]
            if let content = delta["content"] as? String, !content.isEmpty { continuation.yield(.token(content)) }
            if let call = delta["function_call"] as? [String: Any], let name = call["name"] as? String, !name.isEmpty {
                let id = (delta["functions_state_id"] as? String) ?? UUID().uuidString
                calls.append(ToolCall(id: id, name: name, argumentsJSON: jsonString(call["arguments"] ?? [:])))
                finish = .toolCalls
            }
            switch choice["finish_reason"] as? String {
            case "function_call": finish = .toolCalls
            case "length": finish = .length
            case "error": throw RemoteError.http(500, "GigaChat returned invalid function arguments")
            default: break
            }
        }
        for call in calls { continuation.yield(.toolCall(call)) }
        if !calls.isEmpty { finish = .toolCalls }
        if let usage {
            await onUsage?(usage)
            continuation.yield(.usage(usage))
        }
        continuation.yield(.finished(finish))
    }

    private static func messages(_ input: [EngineMessage]) -> [[String: Any]] {
        var callNames: [String: String] = [:]
        for message in input {
            for call in message.toolCalls { callNames[call.id] = call.name }
        }
        var result: [[String: Any]] = []
        for message in input {
            if message.role == .tool {
                result.append([
                    "role": "function",
                    "name": callNames[message.toolCallID ?? ""] ?? "tool",
                    "content": jsonString(["result": message.content]),
                ])
                continue
            }
            if message.toolCalls.isEmpty {
                result.append(["role": message.role.rawValue, "content": message.content])
                continue
            }
            for (index, call) in message.toolCalls.enumerated() {
                result.append([
                    "role": "assistant",
                    "content": index == 0 ? message.content : "",
                    "functions_state_id": call.id,
                    "function_call": ["name": call.name, "arguments": jsonObject(call.argumentsJSON)],
                ])
            }
        }
        return result
    }

    private static func jsonObject(_ text: String) -> Any {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? [:]
    }

    private static func jsonString(_ value: Any) -> String {
        if let text = value as? String { return text }
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? Int(value as? String ?? "") ?? 0
    }

    private static func errorMessage(_ data: Data) -> String {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (object?["message"] as? String) ?? (object?["error"] as? String)
            ?? (object?["error"] as? [String: Any]).flatMap { errorText($0) }
            ?? String(decoding: data.prefix(1000), as: UTF8.self)
    }

    private static func errorText(_ value: Any) -> String? {
        if let text = value as? String { return text }
        if let object = value as? [String: Any] { return object["message"] as? String }
        return nil
    }
}
