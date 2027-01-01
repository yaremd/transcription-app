import SwiftUI
import WebKit

/// The seal, alive: it breathes, looks at the pointer, and answers a click.
/// Where it is touched decides what it does: a sneeze, a giggle, a wave.
/// Brushed with the pointer its fur gets ruffled, and it shakes itself out.
///
/// It is drawn by `Support/Mascot/seal.js`, the same file the website can use,
/// in a small clear web view that loads nothing and keeps nothing. The still
/// picture stands in until the first frame is ready, and stays if there never
/// is one.
struct LiveSeal: View {
    enum Mood: String { case idle, write, sleep }

    let mood: Mood
    var size: CGFloat = 210

    /// Asleep its flippers reach the sides of the frame, and sneezing, waving
    /// or startled it takes more room than that. The sheet it is drawn on goes
    /// this far past the frame, over whatever is there, so nothing is cut off.
    private var spare: CGFloat { (size / 8).rounded() }

    @State private var ready = false
    @Environment(\.controlActiveState) private var active

    var body: some View {
        ZStack {
            if !ready {
                Image("Seal-\(mood.rawValue)")
                    .resizable()
                    .interpolation(.high)
            }
            if !DemoMode.isDrawn, !LocalScribeApp.isRunningTests {
                SealCanvas(mood: mood, going: active != .inactive, size: size, spare: spare, ready: $ready)
                    .padding(-spare)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct SealCanvas: NSViewRepresentable {
    let mood: LiveSeal.Mood
    let going: Bool
    let size: CGFloat
    let spare: CGFloat
    @Binding var ready: Bool

    /// Every hair is worth drawing on the big one. Both are as large as their
    /// stills: the zoom makes up for the spare room.
    private var options: String {
        let zoom = size / (size + spare * 2)
        return size > 100
            ? "{ zoom: \(0.84 * zoom), shells: 40, detail: .8, lively: true }"
            : "{ zoom: \(zoom), shells: 22, detail: .5, shadow: false }"
    }

    func makeCoordinator() -> Coordinator { Coordinator(ready: $ready) }

    func makeNSView(context: Context) -> SealWebView {
        let coordinator = context.coordinator
        let view = SealWebView(frame: .zero, configuration: coordinator.configuration())
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = coordinator
        view.spare = spare
        coordinator.view = view
        coordinator.mood = mood
        coordinator.going = going
        coordinator.options = options
        if let page = Bundle.main.url(forResource: "seal", withExtension: "html"),
           let html = try? String(contentsOf: page, encoding: .utf8) {
            view.loadHTMLString(html, baseURL: nil)
        }
        coordinator.followPointer()
        return view
    }

    func updateNSView(_ view: SealWebView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.mood != mood {
            coordinator.mood = mood
            coordinator.run("mascot.set('\(mood.rawValue)')")
        }
        if coordinator.going != going {
            coordinator.going = going
            coordinator.run("mascot.go(\(going))")
        }
    }

    static func dismantleNSView(_ view: SealWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        @Binding private var ready: Bool
        weak var view: SealWebView?
        var mood = LiveSeal.Mood.idle
        var going = true
        var options = "{}"
        private var loaded = false
        private var pointer: Any?
        private var lastLook = 0.0

        init(ready: Binding<Bool>) { _ready = ready }

        func configuration() -> WKWebViewConfiguration {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.userContentController.add(self, name: "seal")
            if let url = Bundle.main.url(forResource: "seal", withExtension: "js"),
               let source = try? String(contentsOf: url, encoding: .utf8) {
                configuration.userContentController.addUserScript(
                    WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
            return configuration
        }

        func run(_ script: String) {
            if loaded { view?.evaluateJavaScript(script) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            run("mascot.start('\(mood.rawValue)', \(options))")
            if !going { run("mascot.go(false)") }
        }

        /// The drawing's process can be ended by macOS. The still comes back.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            loaded = false
            ready = false
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            // The first frame reaches the screen a moment after this. The still
            // fades out under it; taken away at once, it left a blink.
            if message.body as? String == "ready" { withAnimation(.easeIn(duration: 0.2)) { ready = true } }
        }

        /// It watches the pointer anywhere in its window, not only over itself.
        func followPointer() {
            pointer = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { self?.look(event) }
                return event
            }
        }

        private func look(_ event: NSEvent) {
            guard going, event.timestamp - lastLook > 1.0 / 30, let view, let window = view.window, event.window === window else { return }
            lastLook = event.timestamp
            let point = view.convert(event.locationInWindow, from: nil)
            let y = view.isFlipped ? point.y : view.bounds.height - point.y
            run("mascot.look(\(Int(point.x)), \(Int(y)))")
        }

        func stop() {
            if let pointer { NSEvent.removeMonitor(pointer) }
            pointer = nil
            run("mascot.go(false)")
            view?.configuration.userContentController.removeScriptMessageHandler(forName: "seal")
        }
    }
}

/// A picture that takes clicks, not a web page: it never takes the keyboard,
/// has no menu, and lets the page under it scroll.
private final class SealWebView: WKWebView {
    override var acceptsFirstResponder: Bool { false }
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { menu.removeAllItems() }

    /// A click on the spare room around the seal is for what lies under it.
    var spare: CGFloat = 0
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.insetBy(dx: spare, dy: spare).contains(point) ? super.hitTest(point) : nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }
}

/// The seal at the edge of the screen during a recording. Twelve small
/// pictures rather than the live one: a recording needs the graphics chip for
/// the words. Its fur ripples while somebody is talking, and rests when
/// nobody is.
struct EdgeSeal: View {
    @ObservedObject var levels: AudioLevels
    let paused: Bool
    let side: CGFloat

    private static let frames = 12
    @State private var frame = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let talking = !paused && !reduceMotion && max(levels.mic, levels.system) > 0.12
        Group {
            if paused {
                Image("SealEdgeAsleep").resizable().interpolation(.high)
            } else {
                Image("SealEdge").resizable().interpolation(.high)
                    .frame(width: side * CGFloat(Self.frames), height: side)
                    .offset(x: -side * CGFloat(frame))
                    .frame(width: side, height: side, alignment: .leading)
                    .clipped()
            }
        }
        .frame(width: side, height: side)
        .task(id: talking) {
            while talking, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(58))
                frame = (frame + 1) % Self.frames
            }
        }
        .accessibilityHidden(true)
    }
}
