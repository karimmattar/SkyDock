import Foundation
import Testing
@testable import SkyDockDaemonCore
@testable import SkyDockKit

@Suite(.enabled(if: Daemond.available, "Build skydockd first (swift build)"), .serialized)
struct GatewayDaemonTests {
    static let completion: JSONValue = [
        "id": "c1", "object": "chat.completion", "created": 1, "model": "fake-1",
        "choices": [["index": 0, "message": ["role": "assistant", "content": "hi there"], "finish_reason": "stop"]],
        "usage": ["prompt_tokens": 12, "completion_tokens": 3, "total_tokens": 15],
    ]

    /// A port nothing listens on right now.
    static func freePort() throws -> Int {
        let probe = HTTPServer(host: "127.0.0.1", port: 0) { _, respond in respond(.text(200, "")) }
        try probe.start()
        let port = Int(probe.port)
        probe.stop()
        return port
    }

    @Test func servesTheGatewayAndKeepsOnlyMetadata() async throws {
        // A provider on this Mac that speaks the OpenAI format.
        let seen = Locked<[HTTPRequest]>([])
        let upstream = HTTPServer(host: "127.0.0.1", port: 0) { request, respond in
            seen.mutate { $0.append(request) }
            if request.path == "/v1/models" {
                respond(.json(200, ["object": "list", "data": [["id": "fake-1"], ["id": "fake-2"]]]))
            } else {
                respond(.json(200, Self.completion))
            }
        }
        try upstream.start()
        defer { upstream.stop() }

        let test = try TestDaemon()
        let port = try Self.freePort()
        var config = GatewayConfig(enabled: true, port: port, providers: [
            GatewayProvider(id: "fake", name: "Fake", baseURL: "http://127.0.0.1:\(upstream.port)/v1"),
        ])
        let status = try await test.call(DaemonMethod.gatewaySetConfig, ["config": try JSONValue(encoding: config)])
        #expect(status["running"]?.boolValue == true)
        #expect(status["url"]?.stringValue == "http://127.0.0.1:\(port)/v1")

        try await test.call(DaemonMethod.gatewaySetKey, ["provider": "fake", "value": "sk-test"])
        #expect(test.daemon.secrets.secret("gateway.fake") == "sk-test")
        let models = try await test.call(DaemonMethod.gatewayRefreshModels, ["provider": "fake"])
        #expect(models["models"] == ["fake-1", "fake-2"])
        let refreshed = try await test.call(DaemonMethod.gatewayStatus)
        #expect(refreshed["models"]?.arrayValue?.contains("fake/fake-2") == true)
        #expect(refreshed["providers"]?.arrayValue?.first?["keySet"]?.boolValue == true)

        let token = try #require(try await test.call(DaemonMethod.gatewayToken)["token"]?.stringValue)
        #expect(token.hasPrefix("sdg_"))
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"model":"skydock/auto","messages":[{"role":"user","content":"a private sentence"}]}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("hi there"))
        #expect(seen.value.last?.header("authorization") == "Bearer sk-test")

        // Without the token, nothing reaches the provider.
        let before = seen.value.count
        var anonymous = request
        anonymous.setValue(nil, forHTTPHeaderField: "Authorization")
        let (_, refused) = try await URLSession.shared.data(for: anonymous)
        #expect((refused as? HTTPURLResponse)?.statusCode == 401)
        #expect(seen.value.count == before)

        // The log has the metadata, and nothing of the conversation.
        var records: [GatewayRequestRecord] = []
        #expect(try await test.eventually {
            records = try (try await test.call(DaemonMethod.gatewayRequests))["requests"]!.decode([GatewayRequestRecord].self)
            return records.count == 1
        })
        #expect(records.first?.provider == "fake" && records.first?.model == "fake-1")
        #expect(records.first?.inputTokens == 12 && records.first?.outputTokens == 3)
        for suffix in ["", "-wal"] {
            let file = (try? Data(contentsOf: URL(fileURLWithPath: test.daemon.store.path + suffix))) ?? Data()
            #expect(file.range(of: Data("a private sentence".utf8)) == nil)
            #expect(file.range(of: Data("hi there".utf8)) == nil)
        }

        // Settings are checked, and turning it off closes the port.
        await #expect(throws: (any Error).self) {
            try await test.call(DaemonMethod.gatewaySetConfig, ["config": ["enabled": true, "port": 80]])
        }
        config.enabled = false
        let off = try await test.call(DaemonMethod.gatewaySetConfig, ["config": try JSONValue(encoding: config)])
        #expect(off["running"]?.boolValue == false)
        await #expect(throws: (any Error).self) { _ = try await URLSession.shared.data(for: request) }
    }

    @Test func keepsSettingsAcrossRestartsAndSharesAgentKeys() async throws {
        let test = try TestDaemon()
        let config = GatewayConfig(enabled: false, providers: [GatewayProvider(preset: GatewayPresets.preset("anthropic")!, models: ["m"])],
                                   routes: [GatewayRoute(name: "smart", targets: [GatewayTarget(provider: "anthropic", model: "m")])])
        try await test.call(DaemonMethod.gatewaySetConfig, ["config": try JSONValue(encoding: config)])
        // The agents' Anthropic key serves the gateway too.
        try await test.call(DaemonMethod.secretsSet, ["name": "ANTHROPIC_API_KEY", "value": "sk-ant-shared"])
        let status = try await test.call(DaemonMethod.gatewayStatus)
        #expect(status["providers"]?.arrayValue?.first?["keySet"]?.boolValue == true)
        #expect(status["models"] == ["skydock/smart", "skydock/auto", "anthropic/m"])

        DaemonQueue.state.sync {
            test.daemon.gateway.stop()
            test.daemon.gateway.start()
        }
        #expect(test.daemon.gateway.config == (try config.validated()))
        let unknown = try? await test.call(DaemonMethod.gatewaySetKey, ["provider": "nobody", "value": "x"])
        #expect(unknown == nil)
    }
}
