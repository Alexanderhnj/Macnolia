import Foundation
import Synchronization
import Testing
@testable import ScanEngine

/// One fresh source of free space, read again after changes and while a window is visible.
@Suite("Free space monitor")
@MainActor
struct FreeSpaceMonitorTests {
    /// A fake volume whose figures the test changes; counts reads.
    final class FakeVolume: Sendable {
        let state = Mutex<(free: [Int64], reads: Int)>((free: [100_000_000_000], reads: 0))
        func set(_ values: [Int64]) { state.withLock { $0.free = values } }
        var reads: Int { state.withLock { $0.reads } }
        /// Each read takes the next value; the last one repeats.
        func read() -> VolumeInfo? {
            state.withLock { s in
                s.reads += 1
                let v = s.free.count > 1 ? s.free.removeFirst() : s.free[0]
                return VolumeInfo(name: "Test", total: 500_000_000_000, available: v - 10_000_000_000,
                                  availableForImportantUse: v, snapshots: [])
            }
        }
    }

    /// A clock that never waits; records what was asked.
    final class FakeClock: Sendable {
        let asked = Mutex<[Duration]>([])
        func sleep(_ d: Duration) async { asked.withLock { $0.append(d) }; await Task.yield() }
    }

    func monitor(_ v: FakeVolume, _ c: FakeClock) -> FreeSpaceMonitor {
        FreeSpaceMonitor(reader: { v.read() }, sleep: { await c.sleep($0) })
    }

    @Test func freeIsWhatFinderShows() {
        let v = VolumeInfo(name: "x", total: 500, available: 200, availableForImportantUse: 222, snapshots: [])
        #expect(v.free == 222)
        #expect(v.purgeable == 22)
        // A stale or missing important figure never shows less than free right now.
        #expect(VolumeInfo(name: "x", total: 500, available: 200, availableForImportantUse: 0, snapshots: []).free == 200)
    }

    @Test func eachRefreshReadsAgain() async {
        let v = FakeVolume(), c = FakeClock()
        let m = monitor(v, c)
        await m.refresh()
        v.set([120_000_000_000])
        await m.refresh()
        #expect(v.reads == 2)
        #expect(m.volume?.free == 120_000_000_000)
    }

    @Test func afterARemovalItReadsUntilTheFigureSettles() async {
        let v = FakeVolume(), c = FakeClock()
        let m = monitor(v, c)
        var seen: [Int64] = []
        m.onChange = { seen.append($0.free) }
        // APFS reports the freed space over a few seconds, then holds still.
        v.set([100_000_000_000, 108_000_000_000, 110_000_000_000, 110_010_000_000])
        await m.settle()
        #expect(m.volume?.free == 110_010_000_000)
        #expect(seen == [100_000_000_000, 108_000_000_000, 110_000_000_000, 110_010_000_000])
        #expect(c.asked.withLock { $0 } == Array(FreeSpaceMonitor.settleDelays.prefix(3)))
    }

    @Test func settlingStopsAfterTheLastDelayEvenIfStillMoving() async {
        let v = FakeVolume(), c = FakeClock()
        let m = monitor(v, c)
        v.set((0..<20).map { Int64($0) * 1_000_000_000 + 1 })
        await m.settle()
        #expect(v.reads == FreeSpaceMonitor.settleDelays.count + 1)
    }

    @Test func noChangeNoCallback() async {
        let v = FakeVolume(), c = FakeClock()
        let m = monitor(v, c)
        var calls = 0
        m.onChange = { _ in calls += 1 }
        await m.refresh()
        await m.refresh()
        #expect(calls == 1)
    }

    @Test func timerRunsOnlyWhileAWindowIsVisible() async throws {
        let v = FakeVolume(), c = FakeClock()
        let m = monitor(v, c)
        #expect(!m.isTimerRunning)
        m.windowVisible()
        #expect(m.isTimerRunning)
        for _ in 0..<50 { await Task.yield() }
        let whileVisible = v.reads
        #expect(whileVisible >= 2)
        #expect(c.asked.withLock { $0 }.allSatisfy { $0 == FreeSpaceMonitor.visibleInterval })
        m.windowHidden()
        #expect(!m.isTimerRunning)
        for _ in 0..<50 { await Task.yield() }
        let after = v.reads
        for _ in 0..<50 { await Task.yield() }
        #expect(v.reads == after, "no reads while hidden")
    }

    @Test func readsAreFreshFromTheDisk() throws {
        // The real reader drops cached values first; two reads of a temp folder match statfs.
        let url = FileManager.default.temporaryDirectory
        let a = try #require(VolumeInfo.read(for: url))
        var st = statfs()
        #expect(statfs(url.path, &st) == 0)
        let sf = Int64(st.f_bavail) * Int64(st.f_bsize)
        #expect(abs(a.available - sf) < 2_000_000_000)
        #expect(a.free >= a.available)
    }
}
