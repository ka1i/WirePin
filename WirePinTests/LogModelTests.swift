import Foundation
import Synchronization
import Testing
import WirePinCore
@testable import WirePin

@MainActor
struct LogModelTests {
    @Test(arguments: [false, true])
    func cancelledReadIgnoresLateReplies(fails: Bool) async throws {
        let domain = "WirePin.logs.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let replies = DeferredReply<[LogEntry]>()
        var requests = replies.requests.makeAsyncIterator()
        let model = LogModel(defaults: defaults) { _ in try await replies.value() }
        let read = Task { await model.refresh() }
        let pending = try #require(await requests.next())
        read.cancel()
        if fails { pending.resume(throwing: HelperClientError.transportFailure) }
        else { pending.resume(returning: [LogEntry(source: .helper, event: .started)]) }
        await read.value
        #expect(model.local.isEmpty)
        #expect(model.remote.isEmpty)
        #expect(model.availability == .pending)
        #expect(model.refreshGeneration == 0)
    }

    @Test func readFailuresAreLoggedOnceUntilReadingRecovers() async throws {
        let domain = "WirePin.logs.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let calls = Mutex(0)
        let model = LogModel(defaults: defaults) { _ in
            if calls.withLock({ $0 += 1; return $0 }) != 3 { throw HelperClientError.transportFailure }
            return []
        }
        await model.refresh()
        await model.refresh()
        #expect(model.local.count == 1)
        #expect(model.local.first?.action == .readHelperLogs)
        #expect(model.local.first?.event == .operationFailed)
        #expect(LogModel(defaults: defaults, perform: { _ in [] }).local == model.local)
        await model.refresh()
        await model.refresh()
        #expect(model.local.count == 2)
    }

    @Test func cancelledReadDoesNotLogFailureOrReplaceTheLastResult() async throws {
        let domain = "WirePin.logs.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = LogModel(defaults: defaults) { _ in throw CancellationError() }
        await model.refresh()
        #expect(model.local.isEmpty)
        #expect(model.availability == .pending)
        #expect(model.refreshGeneration == 0)
    }

    @Test func lineCountIncludesTheCommandDiagnosticLines() async throws {
        let domain = "WirePin.logs.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let entry = LogEntry(source: .wireguard, event: .commandCompleted,
            diagnostic: CommandDiagnostic(command: .up, outcome: .failed, exitStatus: 1,
                durationMilliseconds: 1, standardError: "first line\nsecond line"))
        let model = LogModel(defaults: defaults) { _ in [entry] }
        #expect(model.lineCount == 0)
        await model.refresh()
        #expect(model.lineCount == model.text.components(separatedBy: "\n").count)
        #expect(model.lineCount > model.entries.count)
    }

    @Test func aReadInProgressCannotBeClearedAndAnEmptyReplyConfirmsTheEmptyState() async throws {
        let domain = "WirePin.logs.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let model = LogModel(defaults: defaults) { _ in
            for await _ in stream { break }
            return []
        }
        #expect(model.availability == .pending)
        let read = Task { await model.refresh() }
        while !model.busy { await Task.yield() }
        model.record(.started)

        #expect(await model.clear() == .busy)
        #expect(model.local.count == 1)
        continuation.yield(()); continuation.finish()
        await read.value
        #expect(model.availability == .ready)
        #expect(!model.busy)
    }

    @Test func aReadFailureRemainsVisibleAfterTheNextSuccessfulRead() async throws {
        let domain = "WirePin.logs.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let calls = Mutex(0)
        let model = LogModel(defaults: defaults) { _ in
            if calls.withLock({ $0 += 1; return $0 }) == 1 { throw HelperClientError.transportFailure }
            return []
        }
        await model.refresh()
        #expect(model.local.count == 1)
        #expect(model.local.first?.action == .readHelperLogs)
        #expect(model.issue == .readFailed)
        #expect(model.refreshGeneration == 1)
        await model.refresh()
        #expect(model.local.count == 1)
        #expect(model.remote.isEmpty)
        #expect(model.availability == .ready)
        #expect(model.message == nil)
        #expect(model.refreshGeneration == 2)
    }

    @Test func aSuccessfulClearDoesNotLeaveAPersistentStatusMessage() async throws {
        let domain = "WirePin.logs.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = LogModel(defaults: defaults, perform: { _ in [] })
        model.record(.started)

        await model.clear()

        #expect(model.entries.isEmpty)
        #expect(model.message == nil)
        #expect(LogModel(defaults: defaults, perform: { _ in [] }).local.isEmpty)
    }

    @Test func aFailedRefreshPreservesThePreviouslyReadRecords() async throws {
        let domain = "WirePin.logs.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let remote = LogEntry(source: .helper, event: .started)
        let requests = Mutex(0)
        let model = LogModel(defaults: defaults) { operation in
            #expect(operation == .read)
            let count = requests.withLock { $0 += 1; return $0 }
            if count == 1 { return [remote] }
            throw HelperClientError.transportFailure
        }

        await model.refresh()
        await model.refresh()

        #expect(model.remote == [remote])
        #expect(model.message != nil)
        #expect(!model.busy)
    }

    @Test func aClearRetryRemovesThePreviousFailureWithoutLosingCachedLogsEarly() async throws {
        let domain = "WirePin.logs.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let remote = LogEntry(source: .helper, event: .connected)
        let clears = Mutex(0)
        let model = LogModel(defaults: defaults) { operation in
            if operation == .read { return [remote] }
            if clears.withLock({ $0 += 1; return $0 }) == 1 { throw HelperClientError.transportFailure }
            return []
        }
        await model.refresh()
        model.record(.started)

        await model.clear()
        #expect(model.local.isEmpty)
        #expect(model.remote == [remote])
        #expect(model.message != nil)
        #expect(model.failure?.cause == .transportFailure)
        #expect(model.clearFailureTitle == "无法连接助手")

        await model.clear()
        #expect(model.entries.isEmpty)
        #expect(model.message == nil)
    }
}
