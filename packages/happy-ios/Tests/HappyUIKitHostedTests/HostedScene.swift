#if canImport(UIKit)
import UIKit
import XCTest

/// The host's window scene once it is in the foreground. These tests are
/// for what only a running application gives a view, so without one they
/// fail; they never skip.
@MainActor
func hostedActiveScene(file: StaticString = #filePath, line: UInt = #line) async throws -> UIWindowScene {
    HostedWindowSweep.start()
    let deadline = ContinuousClock.now + .seconds(10)
    var found: UIWindowScene?
    while found == nil, ContinuousClock.now < deadline {
        found = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        if found == nil { try await Task.sleep(for: .milliseconds(50)) }
    }
    return try XCTUnwrap(found, "the host has no foreground active window scene", file: file, line: line)
}

/// A window of `scene`, key and visible over the host's, with `root`, by
/// default an empty screen to put views on.
@MainActor
func hostedKeyWindow(in scene: UIWindowScene, root: UIViewController = UIViewController()) -> UIWindow {
    let window = UIWindow(windowScene: scene)
    window.rootViewController = root
    window.makeKeyAndVisible()
    return window
}

/// Lets go of the windows a finished test hid. A window made on a scene
/// stays among its windows, hidden or not, until its `windowScene` is set
/// to nil, so each test's screens stayed in the host for the rest of the
/// run, their animations included: by the middle of the run over a hundred
/// hidden windows held some fifteen thousand animated layers, Core
/// Animation went through them on every commit, and the timing tests that
/// came late were slow for what the early ones left. A hidden window is
/// still its views' window, too, so nothing in it heard it had gone: the
/// Happy Cloud screens' sky went on drawing a frame a display tick in the
/// tests after them. After each test, what its hidden windows hold leaves
/// them (every view hears `didMoveToWindow` with none, and stops) and the
/// windows leave the scene; UIKit's own windows (the keyboard's) and the
/// host's stay.
@MainActor
enum HostedWindowSweep {
    private static var observer: HostedWindowSweepObserver?

    /// Sweeps after every test from now on; the first scene asked for starts it.
    static func start() {
        guard observer == nil else { return }
        let observer = HostedWindowSweepObserver()
        self.observer = observer
        XCTestObservationCenter.shared.addTestObserver(observer)
    }

    static func sweep() {
        let uikit = Bundle(for: UIWindow.self)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where window.isHidden {
                let kind = type(of: window)
                guard kind == UIWindow.self || Bundle(for: kind) != uikit else { continue }
                window.rootViewController = nil
                for view in window.subviews { view.removeFromSuperview() }
                window.windowScene = nil
            }
        }
    }
}

private final class HostedWindowSweepObserver: NSObject, XCTestObservation {
    func testCaseDidFinish(_ testCase: XCTestCase) {
        MainActor.assumeIsolated { HostedWindowSweep.sweep() }
    }
}

/// Calls back on every display frame, so a blocked main thread shows as a gap.
@MainActor
final class TickRecorder: NSObject {
    private var link: CADisplayLink?
    private let onTick: (CFTimeInterval) -> Void

    init(_ onTick: @escaping (CFTimeInterval) -> Void) {
        self.onTick = onTick
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) { onTick(link.timestamp) }

    func stop() {
        link?.invalidate()
        link = nil
    }
}
#endif
