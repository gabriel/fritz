import Foundation
import Fritz
import XCTest
@testable import FritzApp

@MainActor final class RemoteToolProviderTests: XCTestCase {
    func testSavedKeysAreIsolatedAndReplacementRevokesApproval() async throws {
        let agent = fixtureAgent()
        defer { agent.stop() }
        let service = "dev.fritz.tests.keys.\(UUID())"
        let root = try directory()
        let owner = APIConnections(keychainService: service, agent: agent)
        let detection = try XCTUnwrap(KeyedAPI.all.first { $0.id == "detect_language" })
        let translation = try XCTUnwrap(KeyedAPI.all.first { $0.id == "deepl_free" })
        defer {
            try? owner.remove(detection)
            try? owner.remove(translation)
            owner.stop()
        }
        XCTAssertThrowsError(try owner.save(detection, key: "key\nsecond-header", enabled: true))
        try owner.save(detection, key: "detection-fixture", enabled: true)
        try owner.save(translation, key: "translation-fixture", enabled: false)
        let restored = APIConnections(keychainService: service, agent: agent)
        restored.start()
        defer { restored.stop() }
        let original = restored.grants
        XCTAssertNil(original[translation.id])
        XCTAssertTrue(restored.saved.contains(translation.id))
        try restored.save(translation, key: "", enabled: true)
        let args = ["service": detection.id, "text": "Bonjour"]
        let languages = try await restored.execute(.apiDetectLanguage, args: args, scope: original, directory: root) { approval in
            XCTAssertTrue(approval.destination.contains("Detect Language"))
            XCTAssertEqual(approval.content, "Bonjour")
            return true
        }
        XCTAssertEqual(languages["results"] as? [[String: String]], [["language": "fr", "score": "0.95"]])
        do {
            _ = try await restored.execute(.apiDetectLanguage, args: args, scope: original, directory: root) { _ in
                do { try restored.save(detection, key: "replacement", enabled: true) }
                catch { XCTFail("Key replacement failed"); return false }
                return true
            }
            XCTFail("A pending call must not inherit a new credential.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed")) }
        try restored.remove(detection)
        restored.start()
        XCTAssertEqual(restored.saved, [translation.id])
        XCTAssertNotNil(restored.grants[translation.id])
    }

    func testSpeechAndTranslationCannotUseEachOthersGrants() async throws {
        let agent = fixtureAgent()
        defer { agent.stop() }
        let root = try directory()
        let connections = APIConnections(keychainService: "dev.fritz.tests.keys.\(UUID())", agent: agent)
        let translation = try XCTUnwrap(KeyedAPI.all.first { $0.id == "deepl_free" })
        let speech = try XCTUnwrap(KeyedAPI.all.first { $0.id == "deepgram" })
        defer {
            try? connections.remove(translation)
            try? connections.remove(speech)
            connections.stop()
        }
        try connections.save(translation, key: "translation-fixture", enabled: true)
        try connections.save(speech, key: "speech-fixture", enabled: true)
        let scope = connections.grants
        let args = ["service": translation.id, "text": "Hello", "target": "DE"]
        do {
            _ = try await connections.execute(.apiSpeech, args: args, scope: scope, directory: root) { _ in
                XCTFail("Invalid service must be rejected before approval."); return false
            }
            XCTFail("Unexpected service accepted.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("enabled service")) }
        let result = try await connections.execute(.apiTranslate, args: args, scope: scope, directory: root) { approval in
            XCTAssertTrue(approval.title.contains("DE"))
            return true
        }
        XCTAssertEqual(result["translation"] as? String, "Hallo")
        let audio = try await connections.execute(.apiSpeech, args: ["service": speech.id, "text": "Hallo"],
                                                  scope: scope, directory: root) { _ in true }
        let filename = try XCTUnwrap(audio["filename"] as? String)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(filename)), Data("ID3voice".utf8))
        XCTAssertFalse(String(describing: audio).contains("speech-fixture"))
    }

    func testTruncatedAudioIsNotSaved() async throws {
        let agent = fixtureAgent()
        defer { agent.stop() }
        let root = try directory()
        let connections = APIConnections(keychainService: "dev.fritz.tests.keys.\(UUID())", agent: agent)
        let speech = try XCTUnwrap(KeyedAPI.all.first { $0.id == "deepgram" })
        defer { try? connections.remove(speech) }
        try connections.save(speech, key: "speech-fixture", enabled: true)
        do {
            _ = try await connections.execute(.apiSpeech, args: ["service": speech.id, "text": "Truncated"],
                                              scope: connections.grants, directory: root) { _ in true }
            XCTFail("A missing audio chunk must fail the request.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Incomplete response"))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testElevenLabsVoicePersistenceApprovalAndRevocation() async throws {
        let agent = fixtureAgent()
        defer { agent.stop() }
        let root = try directory()
        let service = "dev.fritz.tests.audio.\(UUID())"
        let client = ElevenLabs(keychainService: service, agent: agent)
        defer { try? client.disconnect(); client.stop() }
        do {
            try await client.loadVoices(key: "rejected")
            XCTFail("Rejected credentials must not connect.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Access denied.")
            XCTAssertFalse(client.enabled)
        }
        try await client.loadVoices(key: "fixture-key")
        XCTAssertEqual(client.voice?.id, "stock")
        try client.select("narrator")
        try await client.loadVoices()
        XCTAssertEqual(client.voice?.id, "narrator")
        client.stop()

        let restored = ElevenLabs(keychainService: service, agent: agent)
        restored.start()
        defer { restored.stop() }
        XCTAssertEqual(restored.voice?.name, "Robin")
        let revision = restored.revision
        do {
            _ = try await restored.generate(text: "Hello", effect: false, revision: revision, directory: root) { _ in false }
            XCTFail("Declining must prevent generation.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("declined")) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

        let file = try await restored.generate(text: "Hello", effect: false, revision: revision, directory: root) { approval in
            XCTAssertTrue(approval.destination.contains("Robin"))
            XCTAssertEqual(approval.content, "Hello")
            return true
        }
        XCTAssertEqual(try Data(contentsOf: file), Data("ID3fixture".utf8))
        let effect = try await restored.generate(text: "Rain", effect: true, revision: revision, directory: root) { approval in
            XCTAssertEqual(approval.content, "Rain")
            return true
        }
        XCTAssertEqual(try Data(contentsOf: effect), Data("ID3rain".utf8))
        do {
            _ = try await restored.generate(text: "Thunder", effect: true, revision: revision, directory: root) { _ in
                do { try restored.disconnect() } catch { XCTFail("Disconnect failed"); return false }
                return true
            }
            XCTFail("Disconnection must invalidate pending approval.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed")) }
        let empty = ElevenLabs(keychainService: service, agent: agent)
        empty.start()
        defer { empty.stop() }
        XCTAssertNil(empty.voice)
    }

    func testStoppingVoiceDiscoveryCancelsTheInFlightAgentRequest() async throws {
        let agent = startAgent(#"""
        import json, signal, sys
        signal.alarm(10)
        def read():
            return json.loads(sys.stdin.readline())
        def result(call, **fields):
            print(json.dumps(dict(id=call["id"], type="result", result=fields)), flush=True)
        watch, request = read(), read()
        assert request["method"] == "integrations.request"
        result(watch, started=True)
        cancel = read()
        assert cancel["method"] == "cancel"
        result(read(), cancelled=cancel["params"]["requestId"] == request["id"])
        sys.stdin.read()
        """#)
        defer { agent.stop() }
        let client = ElevenLabs(keychainService: "dev.fritz.tests.audio.\(UUID())", agent: agent)
        let started = agent.stream(method: "watch")
        let load = Task { try await client.loadVoices(key: "fixture") }
        for try await _ in started { break }
        client.stop()
        do {
            try await load.value
            XCTFail("The outstanding voice request must be cancelled.")
        } catch is CancellationError {}
        let ack = try await agent.request("confirm", as: [String: Bool].self)
        XCTAssertEqual(ack["cancelled"], true)
        XCTAssertFalse(client.enabled)
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // Exercise the real private pipe, including audio split across multiple events.
    private func fixtureAgent() -> AgentClient {
        startAgent(#"""
        import base64, json, sys
        for line in sys.stdin:
            call = json.loads(line)
            assert call["method"] == "integrations.request"
            params = call["params"]
            key, request = params["key"], params["request"]
            def emit(kind, **fields):
                print(json.dumps(dict(id=call["id"], type=kind, **fields)), flush=True)
            if request == dict(operation="detect_language", text="Bonjour"):
                assert key == "detection-fixture"
                result = dict(languages=[dict(language="fr", score="0.95")])
            elif request == dict(operation="translate", service="deepl_free", text="Hello", target="DE"):
                assert key == "translation-fixture"
                result = dict(translation="Hallo")
            elif request == dict(operation="elevenlabs_voices"):
                if key == "rejected":
                    emit("error", message="Access denied.")
                    continue
                assert key == "fixture-key"
                result = dict(voices=[dict(voice_id="first", name="Morgan", is_premade=False),
                                      dict(voice_id="stock", name="Sky", is_premade=True),
                                      dict(voice_id="narrator", name="Robin")])
            else:
                if request["operation"] == "speech":
                    assert request["service"] == "deepgram" and key == "speech-fixture"
                    audio = b"ID3voice"
                elif request == dict(operation="elevenlabs_speech", text="Hello", voice="narrator"):
                    assert key == "fixture-key"
                    audio = b"ID3fixture"
                else:
                    assert request == dict(operation="elevenlabs_sound_effect", text="Rain") and key == "fixture-key"
                    audio = b"ID3rain"
                for chunk in [audio[:3], audio[3:]]:
                    if request["text"] == "Truncated" and chunk != b"ID3":
                        continue
                    emit("integration_audio", text=base64.b64encode(chunk).decode())
                result = dict(audioBytes=len(audio))
            emit("result", result=result)
        """#)
    }

    private func startAgent(_ script: String) -> AgentClient {
        let agent = AgentClient(executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                                arguments: ["-u", "-c", script], environment: ["PATH": "/usr/bin:/bin"])
        agent.start()
        return agent
    }
}
