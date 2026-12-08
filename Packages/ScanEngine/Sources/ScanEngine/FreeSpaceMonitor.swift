import Foundation

/// The one source of free space for the whole app. It reads fresh each time and refreshes:
/// - right after anything is removed or put back, then again a few times until the figure
///   settles (APFS can take some seconds to report freed space);
/// - when the window becomes active;
/// - every few seconds while a window is visible, and never while none is.
@MainActor
public final class FreeSpaceMonitor {
    public typealias Reader = @Sendable () -> VolumeInfo?
    public typealias Sleeper = @Sendable (Duration) async -> Void

    /// The latest reading. Set only from a fresh read.
    public private(set) var volume: VolumeInfo?
    /// Called on the main actor after every read that changed `volume`.
    public var onChange: (VolumeInfo) -> Void = { _ in }

    public static let visibleInterval: Duration = .seconds(5)
    /// Re-reads after a change: soon, then spaced out.
    public static let settleDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(3), .seconds(5)]
    /// Two readings this close count as settled.
    public static let settledWithin: Int64 = 50_000_000

    private let reader: Reader
    private let sleep: Sleeper
    private var timer: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    public private(set) var reads = 0

    public init(reader: @escaping Reader = { VolumeInfo.read(for: URL(fileURLWithPath: NSHomeDirectory())) },
                sleep: @escaping Sleeper = { try? await Task.sleep(for: $0) }) {
        self.reader = reader
        self.sleep = sleep
    }

    /// One fresh read, off the main thread.
    public func refresh() async {
        let reader = reader
        let fresh = await Task.detached(priority: .userInitiated) { reader() }.value
        reads += 1
        guard let fresh else { return }
        let changed = volume.map { $0.free != fresh.free || $0.available != fresh.available || $0.total != fresh.total } ?? true
        volume = fresh
        if changed { onChange(fresh) }
    }

    /// Something was removed, moved or put back: read now, then a few more times until two
    /// readings in a row agree.
    public func changed() {
        settling?.cancel()
        settling = Task { [weak self] in
            await self?.settle()
        }
    }

    /// The settle loop, awaitable for tests.
    public func settle() async {
        await refresh()
        var last = volume?.free
        for delay in Self.settleDelays {
            await sleep(delay)
            if Task.isCancelled { return }
            await refresh()
            let now = volume?.free
            if let a = last, let b = now, abs(a - b) <= Self.settledWithin { return }
            last = now
        }
    }

    /// A window became visible (or active): read now and keep a light timer while it stays so.
    public func windowVisible() {
        Task { await refresh() }
        guard timer == nil else { return }
        timer = Task { [weak self, sleep] in
            while !Task.isCancelled {
                await sleep(Self.visibleInterval)
                if Task.isCancelled { return }
                await self?.refresh()
            }
        }
    }

    /// No window is visible: stop the timer. Nothing is read until one shows again.
    public func windowHidden() {
        timer?.cancel()
        timer = nil
    }

    public var isTimerRunning: Bool { timer != nil }
}

extension Notification.Name {
    /// Posted after anything the app removes, moves or puts back, so free space is read again.
    public static let macnoliaDiskChanged = Notification.Name("MacnoliaDiskChanged")
}
