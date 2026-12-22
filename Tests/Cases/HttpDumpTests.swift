import Foundation

/// §11.1 debug HTTP dump: redaction of credentials, no binary/audio body dumping, truncation,
/// and gating on the `dump_http` flag.
enum HttpDumpTests {
    static var all: [TestCase] {
        [
            TestCase("HttpDump.redactsAuthorizationAndApiKeyHeaders") {
                let headers = HttpDump.sanitizedHeaders([
                    "Authorization": "Bearer sk-secret-token",
                    "X-API-Key": "my-key",
                    "X-Other": "visible",
                ])
                expectEqual(headers["Authorization"], "Bearer ***")
                expectEqual(headers["X-API-Key"], "***")
                expectEqual(headers["X-Other"], "visible")
                expectEqual(HttpDump.redactAuthorization("Basic abc"), "***")
                expectEqual(HttpDump.redactAuthorization("bearer lower"), "Bearer ***")
            },

            TestCase("HttpDump.requestDumpRedactsSecretsAndDumpsJsonBody") {
                var request = URLRequest(url: URL(string: "https://llm.example.test/v1/chat/completions")!)
                request.httpMethod = "POST"
                request.setValue("Bearer sk-secret-token", forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data("{\"model\":\"m\",\"messages\":[]}".utf8)
                let dump = HttpDump.describeRequest(request)
                expect(dump.contains("POST https://llm.example.test/v1/chat/completions"))
                expect(dump.contains("Authorization: Bearer ***"))
                expect(!dump.contains("sk-secret-token"))
                expect(dump.contains("{\"model\":\"m\",\"messages\":[]}"))
            },

            TestCase("HttpDump.binaryAndMultipartBodiesOnlyLogByteCount") {
                let wav = WavBuilder.build(pcm: Array(repeating: 3_210, count: 800))
                var asr = URLRequest(url: URL(string: "https://asr.example.test/v1/audio/transcriptions")!)
                asr.httpMethod = "POST"
                asr.setValue("Bearer sk-secret", forHTTPHeaderField: "Authorization")
                asr.setValue("multipart/form-data; boundary=X", forHTTPHeaderField: "Content-Type")
                asr.httpBody = wav
                let requestDump = HttpDump.describeRequest(asr)
                expect(requestDump.contains("body: <\(wav.count) bytes>"))
                expect(!requestDump.contains("RIFF"), "audio bytes must never be dumped")
                expect(!requestDump.contains("sk-secret"))

                let responseDump = HttpDump.describeResponse(
                    status: 200,
                    headers: ["Content-Type": "audio/wav", "X-API-Key": "secret"],
                    body: wav
                )
                expect(responseDump.contains("HTTP 200"))
                expect(responseDump.contains("body: <\(wav.count) bytes>"))
                expect(responseDump.contains("X-API-Key: ***"))
                expect(!responseDump.contains("RIFF"))
            },

            TestCase("HttpDump.longTextBodiesAreTruncated") {
                let long = String(repeating: "a", count: HttpDump.maxBodyChars + 500)
                let dump = HttpDump.describeResponse(
                    status: 200,
                    headers: ["Content-Type": "application/json"],
                    body: Data(long.utf8)
                )
                expect(dump.contains(String(repeating: "a", count: HttpDump.maxBodyChars)))
                expect(dump.contains("…<\(long.utf8.count) bytes>"))
                expect(!dump.contains(String(repeating: "a", count: HttpDump.maxBodyChars + 1)))
            },

            TestCase("HttpDump.loggingIsGatedByDumpFlagAndRedactsInEventMessage") {
                let log = Log.shared
                let previousLevel = log.currentLevel()
                log.clearRecentEvents()
                log.setLevel(.debug)
                defer {
                    log.setHTTPDump(false)
                    log.setLevel(previousLevel)
                    log.clearRecentEvents()
                }

                var request = URLRequest(url: URL(string: "https://api.example.test/v1/chat/completions")!)
                request.httpMethod = "POST"
                request.setValue("Bearer sk-do-not-log", forHTTPHeaderField: "Authorization")
                request.httpBody = Data("{}".utf8)

                log.setHTTPDump(false)
                HttpDump.logRequest(request, category: .llm)
                HttpDump.logResponse(status: 200, category: .llm)
                expectEqual(log.recentEvents().count, 0, "nothing logged while dump_http is off")

                log.setHTTPDump(true)
                HttpDump.logRequest(request, category: .llm)
                HttpDump.logResponse(status: 200, category: .llm)
                let events = log.recentEvents()
                expectEqual(events.count, 2)
                expectEqual(events[0].name, "http_dump")
                expectEqual(events[0].category, LogCategory.diag.rawValue)
                expect(events[0].message.contains("direction=request"))
                expect(events[0].message.contains("***"))
                expect(!events[0].message.contains("sk-do-not-log"), "secrets never reach the log")
                expect(events[1].message.contains("direction=response"))
            },
        ]
    }
}
