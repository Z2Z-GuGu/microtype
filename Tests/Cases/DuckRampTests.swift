import Foundation

@MainActor
final class ManualScheduler: DuckerScheduler {
    struct Item {
        let due: Double
        let block: @MainActor () -> Void
    }

    var now: Double = 0
    var items: [Item] = []
    var scheduledTimes: [Double] = []

    func schedule(after seconds: TimeInterval, _ block: @escaping @MainActor () -> Void) {
        scheduledTimes.append(seconds)
        items.append(Item(due: now + seconds, block: block))
    }

    func advance(by seconds: Double) {
        let target = now + seconds
        while true {
            items.sort { $0.due < $1.due }
            guard let first = items.first, first.due <= target + 1e-9 else { break }
            items.removeFirst()
            now = first.due
            first.block()
        }
        now = target
    }
}

final class FakeVolume: VolumeControlling {
    var defaultDeviceUID: String? = "devA"
    var volumes: [String: Float] = ["devA": 0.8]
    var writes: [(uid: String, value: Float)] = []
    var failAllWrites = false
    var failNextWrites = 0

    func defaultOutputDevice() -> VolumeDevice? {
        guard let uid = defaultDeviceUID, volumes[uid] != nil else { return nil }
        return VolumeDevice(uid: uid, name: uid)
    }

    func readVolume(_ device: VolumeDevice) -> Float? {
        volumes[device.uid]
    }

    func writeVolume(_ device: VolumeDevice, _ value: Float) -> Bool {
        if failAllWrites || failNextWrites > 0 {
            failNextWrites = max(0, failNextWrites - 1)
            return false
        }
        guard volumes[device.uid] != nil else { return false }
        volumes[device.uid] = value
        writes.append((device.uid, value))
        return true
    }

    func deviceExists(uid: String) -> Bool {
        volumes[uid] != nil
    }
}

enum DuckRampTests {
    static let rampMs: Double = 500

    static var all: [TestCase] {
        [
            TestCase("DuckRamp.fullDuckAndRestoreIn25Steps") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                Log.shared.clearRecentEvents()
                let started = session.start(ratio: 0.2, rampMs: rampMs)
                expect(started, "duck should start")
                expectEqual(session.originalVolume, 0.8)
                expectEqual(session.phase, .ducking)
                scheduler.advance(by: 500)
                expectEqual(session.phase, .ducked)
                expectClose(fake.volumes["devA"] ?? -1, 0.16, tolerance: 0.0005)
                expectEqual(fake.writes.count, 25)
                expectEqual(scheduler.scheduledTimes.first ?? 0, 0.02, "20ms per step")
                session.stop()
                expectEqual(session.phase, .restoring)
                scheduler.advance(by: 500)
                expectEqual(session.phase, .idle)
                expectEqual(session.isActive, false)
                expectClose(fake.volumes["devA"] ?? -1, 0.8, tolerance: 0.0005)
                expectEqual(fake.writes.count, 50)
                let names = Log.shared.recentEvents().map { $0.name }
                expect(names.contains("volume_duck_started"))
                expect(names.contains("volume_ducked"))
                expect(names.contains("volume_restored"))
            },
            TestCase("DuckRamp.stepsAreLinearOver500ms") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                _ = session.start(ratio: 0.2, rampMs: rampMs)
                for step in 1...25 {
                    scheduler.advance(by: 0.02)
                    expectEqual(fake.writes.count, step)
                    let expected = Float(0.8) + (Float(0.16) - Float(0.8)) * Float(step) / 25.0
                    expectClose(fake.writes.last?.value ?? -1, expected, tolerance: 0.0002, "step \(step)")
                }
                expectClose(fake.volumes["devA"] ?? -1, 0.16, tolerance: 0.0005)
            },
            TestCase("DuckRamp.zeroVolumeOrNoDeviceDoesNothing") {
                let fake = FakeVolume()
                fake.volumes["devA"] = 0
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                Log.shared.clearRecentEvents()
                expectEqual(session.start(ratio: 0.2, rampMs: rampMs), false)
                expectEqual(session.isActive, false)
                scheduler.advance(by: 1000)
                expect(fake.writes.isEmpty)
                expect(Log.shared.recentEvents().contains { $0.name == "volume_duck_skipped" })
                session.stop()
                expect(fake.writes.isEmpty)

                let fakeNoDevice = FakeVolume()
                fakeNoDevice.defaultDeviceUID = nil
                let session2 = DuckerSession(volume: fakeNoDevice, scheduler: ManualScheduler())
                expectEqual(session2.start(ratio: 0.2, rampMs: rampMs), false)
                expect(fakeNoDevice.writes.isEmpty)
            },
            TestCase("DuckRamp.userChangeDuringDuckingIsNotOverwritten") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                Log.shared.clearRecentEvents()
                _ = session.start(ratio: 0.2, rampMs: rampMs)
                scheduler.advance(by: 0.1)
                expectEqual(fake.writes.count, 5)
                expectClose(fake.volumes["devA"] ?? -1, 0.672, tolerance: 0.001)
                // User manually changes the volume mid-duck.
                fake.volumes["devA"] = 0.5
                scheduler.advance(by: 0.6)
                expectClose(fake.volumes["devA"] ?? -1, 0.5, tolerance: 0.0001, "user value must not be overwritten")
                expectEqual(fake.writes.count, 5, "no writes after user change detected")
                expectEqual(session.userOverrode, true)
                expectEqual(session.isActive, false)
                session.stop()
                scheduler.advance(by: 0.6)
                expectClose(fake.volumes["devA"] ?? -1, 0.5, tolerance: 0.0001)
                expect(Log.shared.recentEvents().contains { $0.name == "volume_user_override" })
            },
            TestCase("DuckRamp.userChangeDuringRestoreIsNotOverwritten") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                Log.shared.clearRecentEvents()
                _ = session.start(ratio: 0.2, rampMs: rampMs)
                scheduler.advance(by: 0.5)
                session.stop()
                scheduler.advance(by: 0.1)
                expectEqual(session.phase, .restoring)
                let writesBefore = fake.writes.count
                fake.volumes["devA"] = 0.9
                scheduler.advance(by: 0.6)
                expectClose(fake.volumes["devA"] ?? -1, 0.9, tolerance: 0.0001)
                expectEqual(fake.writes.count, writesBefore)
                expectEqual(session.isActive, false)
                expect(Log.shared.recentEvents().contains { $0.name == "volume_user_override" })
            },
            TestCase("DuckRamp.deviceSwitchLeavesNewDeviceUntouched") {
                let fake = FakeVolume()
                fake.volumes["devB"] = 0.5
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                _ = session.start(ratio: 0.2, rampMs: rampMs)
                scheduler.advance(by: 0.1)
                // Default output switches to devB mid-recording.
                fake.defaultDeviceUID = "devB"
                scheduler.advance(by: 0.4)
                expectClose(fake.volumes["devA"] ?? -1, 0.16, tolerance: 0.001)
                expectClose(fake.volumes["devB"] ?? -1, 0.5, tolerance: 0.0001, "new device untouched")
                session.stop()
                scheduler.advance(by: 0.5)
                expectClose(fake.volumes["devA"] ?? -1, 0.8, tolerance: 0.001, "original device restored by UID")
                expectClose(fake.volumes["devB"] ?? -1, 0.5, tolerance: 0.0001)
                expect(fake.writes.allSatisfy { $0.uid == "devA" }, "only original device written")
            },
            TestCase("DuckRamp.deviceGoneOnStopSkipsRestoreSafely") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                Log.shared.clearRecentEvents()
                _ = session.start(ratio: 0.2, rampMs: rampMs)
                scheduler.advance(by: 0.5)
                expectEqual(session.phase, .ducked)
                fake.volumes.removeValue(forKey: "devA")
                fake.defaultDeviceUID = nil
                session.stop()
                scheduler.advance(by: 0.6)
                expectEqual(session.isActive, false)
                expectEqual(session.phase, .idle)
                expect(Log.shared.recentEvents().contains { $0.name == "volume_restore_skipped_device_gone" })
            },
            TestCase("DuckRamp.deviceGoneDuringDuckingAbandons") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                Log.shared.clearRecentEvents()
                _ = session.start(ratio: 0.2, rampMs: rampMs)
                scheduler.advance(by: 0.1)
                fake.volumes.removeValue(forKey: "devA")
                scheduler.advance(by: 0.6)
                expectEqual(session.isActive, false)
                expectEqual(session.phase, .idle)
                expect(Log.shared.recentEvents().contains { $0.name == "volume_device_gone" })
            },
            TestCase("DuckRamp.stopBeforeDuckCompletesRestoresFully") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                _ = session.start(ratio: 0.2, rampMs: rampMs)
                scheduler.advance(by: 0.1)
                expectClose(fake.volumes["devA"] ?? -1, 0.672, tolerance: 0.001)
                session.stop()
                scheduler.advance(by: 0.5)
                expectClose(fake.volumes["devA"] ?? -1, 0.8, tolerance: 0.0005)
                expectEqual(session.isActive, false)
                expectEqual(session.phase, .idle)
                expectEqual(fake.writes.count, 5 + 25)
            },
            TestCase("DuckRamp.restoreImmediatelyForProcessExit") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                Log.shared.clearRecentEvents()
                _ = session.start(ratio: 0.2, rampMs: rampMs)
                scheduler.advance(by: 0.1)
                session.restoreImmediately()
                expectClose(fake.volumes["devA"] ?? -1, 0.8, tolerance: 0.0001, "immediate restore writes original")
                expectEqual(session.isActive, false)
                let writesAfter = fake.writes.count
                session.stop()
                scheduler.advance(by: 0.6)
                expectEqual(fake.writes.count, writesAfter, "subsequent stop is a no-op")
                expect(Log.shared.recentEvents().contains { $0.name == "volume_restored" })
            },
            TestCase("DuckRamp.transientWriteFailureDuringRestoreStillRestores") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                Log.shared.clearRecentEvents()
                _ = session.start(ratio: 0.2, rampMs: rampMs)
                scheduler.advance(by: 0.5)
                fake.failNextWrites = 1
                session.stop()
                scheduler.advance(by: 0.5)
                expectClose(fake.volumes["devA"] ?? -1, 0.8, tolerance: 0.0005)
                expectEqual(session.isActive, false)
                expect(Log.shared.recentEvents().contains { $0.name == "volume_write_failed" })
            },
            TestCase("DuckRamp.secondStartWhileActiveIsIgnored") {
                let fake = FakeVolume()
                let scheduler = ManualScheduler()
                let session = DuckerSession(volume: fake, scheduler: scheduler)
                expect(session.start(ratio: 0.2, rampMs: rampMs))
                scheduler.advance(by: 0.1)
                let writes = fake.writes.count
                expectEqual(session.start(ratio: 0.5, rampMs: rampMs), false)
                expectEqual(fake.writes.count, writes)
                scheduler.advance(by: 0.4)
                expectClose(fake.volumes["devA"] ?? -1, 0.16, tolerance: 0.001, "original ramp target preserved")
                expectEqual(session.phase, .ducked)
            },
            TestCase("DuckRamp.sixExitPathsRestoreVolume") {
                // commit, cancel(Esc), deactivate, permission failure, network error, process exit
                for path in ["commit", "cancel", "deactivate", "permission_denied", "network_error", "process_exit"] {
                    let fake = FakeVolume()
                    let scheduler = ManualScheduler()
                    let session = DuckerSession(volume: fake, scheduler: scheduler)
                    _ = session.start(ratio: 0.2, rampMs: rampMs)
                    scheduler.advance(by: path == "commit" ? 0.5 : 0.1)
                    if path == "process_exit" {
                        session.restoreImmediately()
                    } else {
                        session.stop()
                        scheduler.advance(by: 0.5)
                    }
                    expectClose(fake.volumes["devA"] ?? -1, 0.8, tolerance: 0.0005, "\(path) must restore volume")
                    expectEqual(session.isActive, false, "\(path) must leave no active duck")
                }
            },
        ]
    }
}
