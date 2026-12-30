import Foundation
import StudyStore
import Testing

extension NativeSyncTests {
    private func syntheticModelSource() -> StudyCitation {
        StudyCitation(
            source: .block(UUID()), title: "PRIVATE_SYNTHETIC_TITLE",
            excerpt: "The slope is rise divided by run. Homework: solve exercise 3. Velocity means speed with direction.")
    }

    private func exerciseLocalModel(
        configuration: StudyAIConfiguration, service: StudyAIService, source: StudyCitation
    ) async throws {
        let endpoint = try configuration.endpoint()
        #expect(endpoint.isLocal)
        let models = try await service.localModels(at: endpoint)
        #expect(models.contains(configuration.model))
        for (task, question, kind) in [
            (ClassroomTask.homework, "", StudySuggestion.Kind.homework),
            (.vocabulary, "", .word),
            (.question, "What is slope?", .answer),
        ] {
            let plan = try StudyAIRequest(configuration: configuration, task: task, question: question, sources: [source])
            let result = try await service.generate(plan)
            #expect(result.model == configuration.model)
            #expect(result.suggestions.contains { $0.kind == kind })
            #expect(result.suggestions.allSatisfy { $0.citations == [source] })
            do {
                _ = try await service.generate(plan)
                Issue.record("A used model request was unexpectedly accepted")
            } catch let error as StudyAIError {
                #expect(error == .approval)
            }
        }
    }

    /// The shipped URLSession route, including the real HTTP request bytes,
    /// is exercised without a provider, key, private notes or network cost.
    @Test func classroomModelLoopbackHTTPFixture() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["REVIEWPLAN_SOURCE_ROOT"])
        let path = URL(fileURLWithPath: root).appendingPathComponent("script/native_checks/model_loopback.py")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", "-B", "-u", path.path]
        let allowed = ["HOME", "PATH", "TMPDIR"]
        process.environment = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
        let portPipe = Pipe()
        process.standardOutput = portPipe
        try process.run()
        try? portPipe.fileHandleForWriting.close()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        // Read a bounded port announcement. The child prints exactly one
        // line; failure to start causes EOF. No arbitrary network addresses.
        let port = try await Task.detached {
            var bytes = Data()
            while bytes.count < 8,
                let next = try portPipe.fileHandleForReading.read(upToCount: 1), !next.isEmpty
            {
                if next == Data([10]) { break }
                bytes.append(next)
            }
            return Int(String(decoding: bytes, as: UTF8.self))
        }.value
        let number = try #require(port)
        try #require((1...65535).contains(number))
        var config = StudyAIConfiguration()
        config.address = "http://127.0.0.1:\(number)/v1"
        config.model = "reviewplan-synthetic"
        let service = StudyAIService()
        let source = syntheticModelSource()
        try await exerciseLocalModel(configuration: config, service: service, source: source)
        let invalid = try StudyAIRequest(
            configuration: config, task: .question, question: "Reject invented citation", sources: [source])
        do {
            _ = try await service.generate(invalid)
            Issue.record("A nonexistent citation was accepted")
        } catch let error as StudyAIError {
            #expect(error == .references)
        }
        print("CLASSROOM_MODEL transport=real-loopback provider=synthetic-fixture tasks=3 invalidCitationRejected=true")
    }

    /// A real inference engine is opt-in. The model name and loopback
    /// address are supplied by the operator; never discover a remote
    /// provider or read a credential or private classroom document.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVIEWPLAN_REAL_LOCAL_MODEL"] == "1",
        "Requires a separately loaded local inference engine; the HTTP fixture is not a model."))
    func classroomActualLocalModelWithSyntheticLesson() async throws {
        let env = ProcessInfo.processInfo.environment
        var config = StudyAIConfiguration()
        config.address = try #require(env["REVIEWPLAN_REAL_LOCAL_MODEL_ADDRESS"])
        config.model = try #require(env["REVIEWPLAN_REAL_LOCAL_MODEL_ID"])
        config.temperature = 0
        let endpoint = try config.endpoint()
        // Reject non-loopback before the first request.
        try #require(endpoint.isLocal)
        try await exerciseLocalModel(configuration: config, service: StudyAIService(), source: syntheticModelSource())
        print("CLASSROOM_MODEL transport=real-loopback provider=real tasks=3")
    }
}
