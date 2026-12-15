import CoreGraphics
import Foundation
import Synchronization

/// What the tap callback reads from one key event: the type and the autorepeat flag. Nothing else (DEC-12).
struct KeyEvent: Sendable, Equatable {
    let isDown: Bool
    let isAutorepeat: Bool
}

/// A source of key events. The real one is a listen-only event tap. Tests use a fake.
protocol KeyEventSource: Sendable {
    /// Returns false if the system refuses the tap.
    func start(handler: @escaping @Sendable (KeyEvent) -> Void) -> Bool
    func stop()
}

/// A listen-only `CGEvent` tap on key down and key up. It runs on its own thread, not the main thread.
/// The callback never reads the key code, the characters or the modifier flags (hard rule 2).
final class SystemKeyEventSource: KeyEventSource {
    fileprivate final class Context: Sendable {
        let handler: @Sendable (KeyEvent) -> Void
        private let port = Mutex<PortBox?>(nil) // DEFAULT: D-065 (callback thread reads, start thread writes)
        func setPort(_ box: PortBox) { port.withLock { $0 = box } }
        var portBox: PortBox? { port.withLock { $0 } }
        init(handler: @escaping @Sendable (KeyEvent) -> Void) { self.handler = handler }
    }

    /// CFMachPort is thread-safe by Apple's CoreFoundation contract but not marked Sendable.
    fileprivate struct PortBox: @unchecked Sendable {
        let port: CFMachPort
    }

    /// CFRunLoop is thread-safe by Apple's CoreFoundation contract but not marked Sendable.
    private struct LoopHolder: @unchecked Sendable {
        let runLoop: CFRunLoop
        init(_ runLoop: CFRunLoop) { self.runLoop = runLoop }
    }

    /// Holds CF handles that are thread-safe but not marked Sendable; the Mutex guards the struct.
    private struct Running: @unchecked Sendable {
        let context: Context
        let runLoop: CFRunLoop
        let port: PortBox
        let finished: DispatchSemaphore
    }

    typealias PortFactory = @Sendable (UnsafeMutableRawPointer?) -> CFMachPort?
    typealias PortEnabler = @Sendable (CFMachPort, Bool) -> Void
    typealias RunLoopRunner = @Sendable () -> Void

    private let running = Mutex<Running?>(nil)
    private let makePort: PortFactory
    private let enablePort: PortEnabler
    private let runLoop: RunLoopRunner

    convenience init() {
        self.init(
            makePort: { userInfo in
                let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) // no flagsChanged
                return CGEvent.tapCreate(
                    tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                    eventsOfInterest: CGEventMask(mask), callback: keyTapCallback, userInfo: userInfo
                )
            },
            enablePort: { CGEvent.tapEnable(tap: $0, enable: $1) },
            runLoop: { CFRunLoopRun() }
        )
    }

    init(
        makePort: @escaping PortFactory,
        enablePort: @escaping PortEnabler = { _, _ in },
        runLoop: @escaping RunLoopRunner = { CFRunLoopRun() }
    ) {
        self.makePort = makePort
        self.enablePort = enablePort
        self.runLoop = runLoop
    }

    func start(handler: @escaping @Sendable (KeyEvent) -> Void) -> Bool {
        stop()
        let context = Context(handler: handler)
        guard let port = makePort(Unmanaged.passUnretained(context).toOpaque()) else { return false }
        let portBox = PortBox(port: port)
        context.setPort(portBox)

        let ready = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let loopBox = Mutex<LoopHolder?>(nil)
        let runLoopRunner = runLoop
        let thread = Thread {
            defer { finished.signal() }
            let runLoop = CFRunLoopGetCurrent()
            let source = CFMachPortCreateRunLoopSource(nil, portBox.port, 0)
            CFRunLoopAddSource(runLoop, source, .commonModes)
            loopBox.withLock { $0 = LoopHolder(runLoop!) }
            ready.signal()
            runLoopRunner()
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        thread.name = "tells.keyboard.tap"
        thread.start()
        ready.wait()
        guard let runLoop = loopBox.withLock({ $0 })?.runLoop else {
            CFMachPortInvalidate(port)
            finished.wait()
            return false
        }
        enablePort(port, true)
        running.withLock { $0 = Running(context: context, runLoop: runLoop, port: portBox, finished: finished) }
        return true
    }

    func stop() {
        let old = running.withLock { current -> Running? in
            defer { current = nil }
            return current
        }
        guard let old else { return }
        // Hold `old` until the tap thread signals `finished`, so `context` stays valid while callbacks finish.
        withExtendedLifetime(old) {
            enablePort(old.port.port, false)
            CFMachPortInvalidate(old.port.port)
            CFRunLoopStop(old.runLoop)
            old.finished.wait()
        }
    }
}

/// C callback of the tap. It reads only the event type and the autorepeat flag.
private func keyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                            userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let context = Unmanaged<SystemKeyEventSource.Context>.fromOpaque(userInfo).takeUnretainedValue()
    switch type {
    case .keyDown:
        let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        context.handler(KeyEvent(isDown: true, isAutorepeat: repeated))
    case .keyUp:
        context.handler(KeyEvent(isDown: false, isAutorepeat: false))
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        if let box = context.portBox { CGEvent.tapEnable(tap: box.port, enable: true) }
    default:
        break
    }
    return Unmanaged.passUnretained(event)
}
