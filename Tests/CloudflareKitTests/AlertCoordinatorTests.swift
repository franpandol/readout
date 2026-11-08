import Testing
import Foundation
@testable import CloudflareKit

@Suite struct AlertCoordinatorTests {
    private func persistence() -> AlertStatePersistence {
        AlertStatePersistence(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!)
    }

    @Test func notifiesOncePerProblemAndOnRecovery() async {
        let notifier = FakeNotifier()
        let coordinator = AlertCoordinator(notifier: notifier, persistence: persistence())
        let down = Fx.snapshot(tunnels: [Fx.tunnel("home", "down")])
        await coordinator.process(snapshot: down, settings: AppSettings(), now: Fx.now)
        await coordinator.process(snapshot: down, settings: AppSettings(), now: Fx.now)
        #expect(notifier.alerts.count == 1)
        await coordinator.process(snapshot: Fx.snapshot(tunnels: [Fx.tunnel("home", "healthy")]), settings: AppSettings(), now: Fx.now)
        #expect(notifier.alerts.count == 2)
        #expect(notifier.alerts.last?.severity == .info)
    }

    @Test func stateSurvivesRestart() async {
        let store = persistence()
        let n1 = FakeNotifier()
        await AlertCoordinator(notifier: n1, persistence: store)
            .process(snapshot: Fx.snapshot(tunnels: [Fx.tunnel("home", "down")]), settings: AppSettings(), now: Fx.now)
        #expect(n1.alerts.count == 1)

        let n2 = FakeNotifier()   // "relaunched" app: new coordinator, same persisted state
        await AlertCoordinator(notifier: n2, persistence: store)
            .process(snapshot: Fx.snapshot(tunnels: [Fx.tunnel("home", "down")]), settings: AppSettings(), now: Fx.now)
        #expect(n2.alerts.isEmpty)
    }

    @Test func nilSnapshotDoesNothingAndKeepsState() async {
        let store = persistence()
        let notifier = FakeNotifier()
        let c = AlertCoordinator(notifier: notifier, persistence: store)
        await c.process(snapshot: Fx.snapshot(tunnels: [Fx.tunnel("home", "down")]), settings: AppSettings(), now: Fx.now)
        await c.process(snapshot: nil, settings: AppSettings(), now: Fx.now)
        #expect(notifier.alerts.count == 1)
        #expect(store.load().keys.contains("tunnel.id-home"), "a temporary read failure must not look like a recovery")
    }

    @Test func persistenceSurvivesCorruptData() {
        let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
        defaults.set(Data("not json".utf8), forKey: "alerts.active.v1")
        #expect(AlertStatePersistence(defaults: defaults).load().isEmpty)
    }
}
