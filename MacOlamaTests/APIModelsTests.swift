//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import MacOlama

final class APIModelsTests: XCTestCase {
    func testJSONDecodesAllValueKinds() throws {
        let value = try JSONDecoder().decode(
            JSON.self,
            from: Data(#"{"text":"hello","number":2.5,"integer":4,"flag":true,"nothing":null,"items":["a",2]}"#.utf8))
        XCTAssertEqual(
            value,
            .object([
                "text": .string("hello"), "number": .number(2.5), "integer": .number(4),
                "flag": .bool(true), "nothing": .null, "items": .array([.string("a"), .number(2)]),
            ]))
    }

    func testJSONEncodingKeepsIntegralNumbersIntegral() throws {
        let data = try JSONEncoder().encode(JSON.object(["integer": .number(4), "fraction": .number(2.5)]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["integer"] as? Int, 4)
        XCTAssertEqual(object["fraction"] as? Double, 2.5)
    }

    func testInvalidJSONHasSafeFallback() {
        XCTAssertEqual(JSON.parse("not json"), .object([:]))
        XCTAssertEqual(JSON.parse(#"["a",1,"b"]"#).strings, ["a", "b"])
        XCTAssertEqual(JSON.parse(#"{"a":true}"#).strings, [])
    }

    func testOllamaOptionsOverrideOnlyProvidedSamplingValues() {
        var options = OllamaOptions()
        options.temperature = 0.2
        options.top_k = -4
        options.num_predict = 0
        options.seed = -9
        let result = options.sampling(default: SamplingParams(temperature: 0.8, topP: 0.7, maxTokens: 500, seed: 12))
        XCTAssertEqual(result.temperature, 0.2)
        XCTAssertEqual(result.topP, 0.7)
        XCTAssertEqual(result.topK, 0)
        XCTAssertEqual(result.maxTokens, 500)
        XCTAssertEqual(result.seed, 0)
    }

    func testKeepAliveAcceptsNumericAndDurationForms() {
        XCTAssertEqual(KeepAliveValue.seconds(-1).keepAlive, .forever)
        XCTAssertEqual(KeepAliveValue.seconds(0).keepAlive, .unloadNow)
        XCTAssertEqual(KeepAliveValue.seconds(2.5).keepAlive, .seconds(2.5))
        XCTAssertEqual(KeepAliveValue.text("2m").keepAlive, .seconds(120))
        XCTAssertEqual(KeepAliveValue.text("1h").keepAlive, .seconds(3600))
        XCTAssertEqual(KeepAliveValue.text("0s").keepAlive, .unloadNow)
        XCTAssertEqual(KeepAliveValue.text("forever").keepAlive, .forever)
        XCTAssertEqual(KeepAliveValue.text("invalid").keepAlive, .default)
    }

    func testThinkFlagUnderstandsBooleanAndStringRepresentations() {
        XCTAssertEqual(JSON.bool(true).thinkFlag, true)
        XCTAssertEqual(JSON.string("true").thinkFlag, true)
        XCTAssertEqual(JSON.string("off").thinkFlag, false)
        XCTAssertEqual(JSON.string("none").thinkFlag, false)
        XCTAssertNil(JSON.number(1).thinkFlag)
    }

    func testOpenAIContentExtractsOnlyTextAndImageParts() {
        let content = OpenAIContent.parts([
            .init(type: "text", text: "first", image_url: nil),
            .init(type: "image_url", text: nil, image_url: .init(url: "data:image/png;base64,AA==")),
            .init(type: "text", text: "second", image_url: nil),
        ])
        XCTAssertEqual(content.plainText, "first\nsecond")
        XCTAssertEqual(content.imageDataURLs, ["data:image/png;base64,AA=="])
    }

    func testOpenAIRequestReadsReasoningAndJSONSchema() {
        let reasoning = OpenAIChatRequest(
            model: "model", messages: [], response_format: .object(["type": .string("json_object")]), reasoning_effort: "high")
        XCTAssertEqual(reasoning.thinks, true)
        XCTAssertEqual(reasoning.jsonFormat, .object([:]))

        let schema: JSON = .object(["type": .string("object")])
        let structured = OpenAIChatRequest(
            model: "model", messages: [],
            response_format: .object([
                "type": .string("json_schema"),
                "json_schema": .object(["schema": schema]),
            ]),
            chat_template_kwargs: .object(["enable_thinking": .bool(false)]))
        XCTAssertEqual(structured.thinks, false)
        XCTAssertEqual(structured.jsonFormat, schema)
    }

    func testOpenAIRequestEncodesZAIThinkingAndToolStream() throws {
        let request = OpenAIChatRequest(
            model: "glm-5.4", messages: [], stream: true, reasoning_effort: "max", tool_stream: true,
            thinking: .init(type: "enabled"))
        let data = try JSONEncoder().encode(request)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["tool_stream"] as? Bool, true)
        XCTAssertEqual((object["thinking"] as? [String: Any])?["type"] as? String, "enabled")
        XCTAssertEqual(object["reasoning_effort"] as? String, "max")
    }

    func testOpenAISamplingPrefersCompletionTokenLimitAndClampsValues() {
        let request = OpenAIChatRequest(
            model: "model", messages: [], temperature: 0.1, max_tokens: 100, max_completion_tokens: 200,
            seed: -1, top_k: -3)
        let sampling = request.sampling(default: SamplingParams(maxTokens: 50, seed: 7))
        XCTAssertEqual(sampling.maxTokens, 200)
        XCTAssertEqual(sampling.seed, 0)
        XCTAssertEqual(sampling.topK, 0)
    }

    func testRemoteMessagesOmitEmptyTextContent() throws {
        let input = [
            EngineMessage(role: .user, content: "", images: [ImageInput(data: Data([0]))]),
            EngineMessage(role: .assistant, content: ""),
            EngineMessage(role: .user, content: "Question"),
        ]
        let responses = OpenAIResponses.messages(input)
        XCTAssertEqual(responses, [
            .object([
                "type": .string("message"), "role": .string("user"),
                "content": .array([
                    .object(["type": .string("input_image"), "image_url": .string("data:image/png;base64,AA==")])
                ]),
            ]),
            .object([
                "type": .string("message"), "role": .string("user"),
                "content": .array([.object(["type": .string("input_text"), "text": .string("Question")])]),
            ]),
        ])

        let chat = RemoteEngine.openAIMessages(input)
        XCTAssertEqual(chat.count, 2)
        let parts = try XCTUnwrap(chat.first?.content?.second)
        XCTAssertEqual(parts.count, 1)
        XCTAssertEqual(parts[0].type, "image_url")
        XCTAssertNil(parts[0].text)
        XCTAssertEqual(parts[0].image_url?.url, "data:image/png;base64,AA==")
        XCTAssertEqual(chat[1].content?.first, "Question")
    }
}
