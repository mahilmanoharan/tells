import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import MacSensors

private final class DeallocFlag: Sendable {
    private let flag = Mutex(false)
    var isSet: Bool { flag.withLock { $0 } }
    func set() { flag.withLock { $0 = true } }
}

private final class LifetimeProbe: Sendable {
    private let onDeinit: @Sendable () -> Void
    init(onDeinit: @escaping @Sendable () -> Void) { self.onDeinit = onDeinit }
    deinit { onDeinit() }
}

private func makeDummyPort(_ userInfo: UnsafeMutableRawPointer?) -> CFMachPort? {
    var context = CFMachPortContext(version: 0, info: userInfo, retain: nil, release: nil, copyDescription: nil)
    return CFMachPortCreate(nil, { _, _, _, _ in }, &context, nil)
}

private func startWithProbe(source: SystemKeyEventSource, flag: DeallocFlag) -> Bool {
    let probe = LifetimeProbe { flag.set() }
    return source.start { _ in
        _ = probe
    }
}

struct KeyEventTapTests {
    @Test func stopWaitsForTapThreadCleanupAndKeepsContextAlive() {
        let enteredCleanup = DispatchSemaphore(value: 0)
        let allowExit = DispatchSemaphore(value: 0)
        let stopFinished = DispatchSemaphore(value: 0)
        let deallocated = DeallocFlag()

        let source = SystemKeyEventSource(
            makePort: makeDummyPort,
            enablePort: { _, _ in },
            runLoop: {
                CFRunLoopRun()
                enteredCleanup.signal()
                allowExit.wait()
            }
        )

        let started = startWithProbe(source: source, flag: deallocated)
        #expect(started)

        DispatchQueue.global().async {
            source.stop()
            stopFinished.signal()
        }

        #expect(enteredCleanup.wait(timeout: .now() + 2) == .success)
        #expect(stopFinished.wait(timeout: .now() + .milliseconds(50)) == .timedOut)
        #expect(deallocated.isSet == false)

        allowExit.signal()
        #expect(stopFinished.wait(timeout: .now() + 2) == .success)
        #expect(deallocated.isSet == true)
    }

    @Test func stopIsSafeWhenCalledRepeatedlyAndConcurrently() async {
        let unstarted = SystemKeyEventSource(makePort: { _ in nil })
        unstarted.stop()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { unstarted.stop() }
            }
        }

        let source = SystemKeyEventSource(makePort: makeDummyPort)
        #expect(source.start { _ in })
        // Starting again stops the prior tap cleanly before starting the replacement.
        #expect(source.start { _ in })

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { source.stop() }
            }
        }
        source.stop()
    }
}
