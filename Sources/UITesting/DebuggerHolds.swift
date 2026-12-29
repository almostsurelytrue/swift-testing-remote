#if canImport(UIKit)
import Darwin
import Foundation
import XCUIAutomation

/// Keeps waits from timing out while a debugger has the app under test stopped.
///
/// The app is a separate process from the test runner, so when someone stops
/// it at a breakpoint (Xcode's *Debug › Attach to Process*, or `lldb -p`), a
/// test that kept polling would fail after its timeout. Every UITesting wait
/// checks first: while the app is paused in a debugger, the wait holds, its
/// deadline moves out by the time held, and XCUI isn't asked anything (it
/// would hang on a stopped app). A simulator app is a process on the Mac, so
/// the kernel says whether it's traced (`P_TRACED`) and stopped (its Mach
/// task's suspend count).
enum DebuggerHolds {

    /// The process the current test case's app runs in, if XCUI reports it.
    @MainActor
    static var currentProcessIdentifier: pid_t? {
        guard let app = AppSession.current?.app else {
            return nil
        }
        return processIdentifier(of: app)
    }

    /// XCUIApplication knows its process but doesn't publish it, so this
    /// reads it by key, guarded so a future XCUI without it means "no holds".
    @MainActor
    static func processIdentifier(of app: XCUIApplication) -> pid_t? {
        let key = "processID"
        guard app.responds(to: NSSelectorFromString(key)),
              let pid = (app.value(forKey: key) as? NSNumber)?.int32Value, pid > 0
        else {
            return nil
        }
        return pid
    }

    /// Whether `pid` is traced by a debugger and stopped by it.
    static func isPausedInDebugger(_ pid: pid_t) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid,
              info.kp_proc.p_flag & P_TRACED != 0
        else {
            return false
        }
        // A debugger stops a process by suspending its task, which leaves
        // p_stat "running". The task's suspend count tells.
        var task = mach_port_name_t(MACH_PORT_NULL)
        guard task_name_for_pid(mach_task_self_, pid, &task) == KERN_SUCCESS else {
            return false
        }
        defer { mach_port_deallocate(mach_task_self_, task) }
        var basic = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &basic) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(task, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS && basic.suspend_count > 0
    }

    /// Returns once the current test case's app isn't paused in a debugger,
    /// and how long it waited. Pauses longer than a second are announced, and
    /// noted in the transcript.
    @MainActor
    static func waitWhilePaused() async throws -> Duration {
        guard let pid = currentProcessIdentifier, isPausedInDebugger(pid) else {
            return .zero
        }
        let clock = ContinuousClock()
        let start = clock.now
        var announced = false
        while isPausedInDebugger(pid) {
            if !announced, clock.now - start > .seconds(1) {
                announce("The app under test (pid \(pid)) is paused in the debugger. Waits are on hold until it continues.")
                announced = true
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let held = clock.now - start
        if announced {
            announce("The app under test (pid \(pid)) continued after \(held.shortDescription).")
        }
        return held
    }

    private static func announce(_ message: String) {
        Transcript.current?.record("hold: \(message)")
        // Standard error isn't buffered, so this shows while the test is held.
        FileHandle.standardError.write(Data("UITesting: \(message)\n".utf8))
    }
}
#endif
