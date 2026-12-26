#if canImport(CSheprdrMoonlight)
import Foundation
import Testing
@testable import SheprdrCompanion

@MainActor struct MoonlightLifetimeTests {
    @Test func anotherDesktopStartsWhileTheFirstHelperIsStillRetained() async throws {
        let held = MoonlightDesktopSession.retirement.hold(for: "studio") {}
        defer { withExtendedLifetime(held) {} }
        let independent = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                try await MoonlightDesktopSession.waitForRetirement(of: "office")
                return true
            }
            group.addTask {
                try await Task.sleep(for: .seconds(1))
                return false
            }
            defer { group.cancelAll() }
            return try await group.next()
        }
        #expect(independent == true)
    }

    @Test func replacementWaitsForPendingCaptureAndAsyncDestructionEvenIfAnotherWaiterCancels() async throws {
        let retirement = MoonlightRetirement()
        let release = DispatchSemaphore(value: 0)
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        var pendingCapture: MoonlightRetirement.Lifetime? = retirement.hold(for: "studio") {
            signal.finish()
            #expect(release.wait(timeout: .now() + 5) == .success)
        }
        defer { release.signal() }

        // Disconnect dropped the session's reference but a screenshot still owns the handle.
        weak var lifetime = pendingCapture
        var prepared = false
        var waiting = false
        let replacement = Task {
            waiting = true
            try await retirement.wait(for: "studio")
            prepared = true
        }
        while !waiting { await Task.yield() }
        #expect(lifetime != nil)
        #expect(!prepared)
        pendingCapture = nil
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        #expect(lifetime == nil)

        var cancelling = false
        let abandoned = Task {
            cancelling = true
            try await retirement.wait(for: "studio")
        }
        while !cancelling { await Task.yield() }
        abandoned.cancel()
        await #expect(throws: CancellationError.self) { try await abandoned.value }
        #expect(!prepared)

        release.signal()
        try await replacement.value
        #expect(prepared)
    }

    @Test func cancelledReplacementDoesNotPrepareEvenWhenNoTeardownIsPending() async {
        let replacement = Task {
            try await MoonlightDesktopSession.waitForRetirement(of: "living-room")
        }
        replacement.cancel()
        await #expect(throws: CancellationError.self) { try await replacement.value }
    }
}
#endif
