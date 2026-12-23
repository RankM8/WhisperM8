import XCTest
@testable import WhisperM8

@MainActor
final class ExpiredAccountSwitchTests: XCTestCase {
    func testExpiredSingleSwitchReportsTheLastReasonOnceWithoutRestarting() async throws {
        let world = AccountSwitchCoordinatorTests.World()
        let id = world.addSession("Blumenbeet", running: true, status: .idle)
        world.drafts.insert(id)
        let coordinator = AccountSwitchCoordinator(dependencies: world.dependencies)
        coordinator.schedule([(id, .turnRunning)], targetProfile: "Studio", targetName: "Studio")
        await coordinator.recheckPending()
        XCTAssertEqual(coordinator.pending[id]?.reason, .unsentInput)
        world.clock.addTimeInterval(AccountSwitchCoordinator.maxPendingAge + 1)
        world.drafts.remove(id)
        await coordinator.recheckPending()
        await coordinator.recheckPending()
        XCTAssertTrue(world.terminated.isEmpty && world.moved.isEmpty && coordinator.pending.isEmpty)
        XCTAssertEqual(coordinator.relocationHistory.notices.count, 1)
        let notice = try XCTUnwrap(coordinator.relocationHistory.notices.first)
        XCTAssertEqual(notice.title, "Blumenbeet")
        XCTAssertTrue(notice.target.contains("Studio"))
        let expiration = try XCTUnwrap(notice.expiration)
        XCTAssertEqual(expiration.sessionID, id)
        XCTAssertEqual(expiration.reason, .unsentInput)
        XCTAssertFalse(expiration.fromBulkMove)
        XCTAssertEqual(expiration.destination, .init(mode: .claude, name: "Studio"))
        XCTAssertEqual(notice.failure, expiration.message)
        XCTAssertTrue(expiration.message.contains(expiration.explanation))
    }

    func testRestoredSwitchReportsEachWaitReasonAndCancellationDoesNotExpire() async throws {
        let world = AccountSwitchCoordinatorTests.World()
        let coordinator = AccountSwitchCoordinator(dependencies: world.dependencies)
        var messages = Set<String>()
        for reason in [AccountSwitchPlanner.WaitReason.turnRunning, .awaitingInput, .unsentInput, .backgroundTasks] {
            let id = world.addSession("Kräuter", running: true, status: .working)
            let old = AccountSwitchCoordinator.PendingSwitch(targetProfile: nil, targetName: "main", reason: reason,
                since: world.clock.addingTimeInterval(-AccountSwitchCoordinator.maxPendingAge - 1))
            coordinator.restore(try XCTUnwrap(HandoverPendingAccountSwitch(old).pendingSwitch), for: id)
            await coordinator.recheckPending()
            let notice = try XCTUnwrap(coordinator.relocationHistory.notices.last)
            XCTAssertEqual(notice.expiration?.reason, reason)
            XCTAssertEqual(notice.expiration?.sessionID, id)
            messages.insert(try XCTUnwrap(notice.failure))
        }
        XCTAssertEqual(messages.count, 4)
        let cancelled = world.addSession("Rosen", running: true, status: .working)
        coordinator.schedule([(cancelled, .turnRunning)], targetProfile: nil, targetName: "main")
        coordinator.cancel(sessionID: cancelled)
        world.clock.addTimeInterval(AccountSwitchCoordinator.maxPendingAge + 1)
        await coordinator.recheckPending()
        XCTAssertEqual(coordinator.relocationHistory.notices.count, 4)
        XCTAssertTrue(world.terminated.isEmpty && world.moved.isEmpty)
    }
}
