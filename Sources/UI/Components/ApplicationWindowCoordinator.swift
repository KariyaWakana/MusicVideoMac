import SwiftUI
import AppKit

/// AppKit callbacks only originate from an explicit system close/quit request.
/// The confirmation is a normal window, never a nested modal event loop.
@MainActor
final class ApplicationWindowCoordinator: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var lifecycle: ApplicationLifecycle?
    private var allowTermination = false
    private var confirmationWindow: NSWindow?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if allowTermination { return .terminateNow }
        guard let lifecycle else { return .terminateNow }
        if lifecycle.request(.quit, approval: { [weak self] in
            self?.allowTermination = true
            sender.terminate(nil)
        }) { return .terminateNow }
        presentConfirmation()
        return .terminateCancel
    }

    func shouldClose(_ window: NSWindow) -> Bool {
        guard let lifecycle else { return true }
        if lifecycle.request(.windowClose, approval: { [weak window] in window?.close() }) { return true }
        presentConfirmation()
        return false
    }

    private func presentConfirmation() {
        guard let lifecycle, lifecycle.pending != nil else { return }
        if let confirmationWindow { confirmationWindow.makeKeyAndOrderFront(nil); return }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 360),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = L10n.text("Unsaved Changes and Active Tasks")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: LifecycleConfirmationView(lifecycle: lifecycle, dismissWindow: { [weak self] in self?.dismissConfirmation() }))
        window.contentMinSize = NSSize(width: 540, height: 240)
        window.contentMaxSize = NSSize(width: 540, height: CGFloat.greatestFiniteMagnitude)
        window.center()
        confirmationWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    private func dismissConfirmation() {
        confirmationWindow?.close()
        confirmationWindow = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === confirmationWindow else { return }
        if let id = lifecycle?.pending?.id { lifecycle?.cancel(id: id) }
        confirmationWindow = nil
    }
}

private struct LifecycleConfirmationView: View {
    let lifecycle: ApplicationLifecycle
    let dismissWindow: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let request = lifecycle.pending {
                Text(LocalizedStringKey(request.kind == .quit ? "Quit Music Video Generator?" : "Close This Album Window?")).font(.headline)
                Text(LocalizedStringKey(request.stopping
                     ? "Waiting for rendering and file operations to stop safely. Completed files and verified ripped tracks are kept."
                     : "Save album changes before continuing? Quitting also cancels active rendering and ripping, and waits for file operations to stop. Closing this window leaves background renders running."))
                    .font(.callout)
                if let error = request.error {
                    ScrollView { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 80)
                }
                HStack {
                    Button(LocalizedStringKey(request.stopping ? "Cancel Quitting" : "Cancel")) {
                        lifecycle.cancel(id: request.id); dismissWindow()
                    }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if request.stopping { ProgressView().controlSize(.small) }
                    else {
                        Button("Continue Without Saving", role: .destructive) {
                            lifecycle.resolve(id: request.id, save: false)
                            if lifecycle.pending == nil { dismissWindow() }
                        }
                        Button("Save and Continue") {
                            lifecycle.resolve(id: request.id, save: true)
                            if lifecycle.pending == nil { dismissWindow() }
                        }.keyboardShortcut(.defaultAction).appPrimaryActionStyle()
                    }
                }
            }
        }.padding(24).frame(width: 540)
            .onChange(of: lifecycle.pending?.id) { _, id in
                if id == nil { dismissWindow() }
            }
    }
}

struct AlbumWindowCloseGuard: NSViewRepresentable {
    let coordinator: ApplicationWindowCoordinator
    func makeNSView(context: Context) -> GuardView { GuardView(coordinator: coordinator) }
    func updateNSView(_ nsView: GuardView, context: Context) { nsView.attach() }
    static func dismantleNSView(_ nsView: GuardView, coordinator: ()) { nsView.detach() }

    final class GuardView: NSView {
        private let proxy: DelegateProxy
        init(coordinator: ApplicationWindowCoordinator) { proxy = DelegateProxy(coordinator: coordinator); super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); attach() }
        func attach() {
            guard let window, window.delegate !== proxy else { return }
            detach()
            proxy.window = window; proxy.original = window.delegate
            window.delegate = proxy
        }
        func detach() {
            if let window = proxy.window, window.delegate === proxy { window.delegate = proxy.original }
            proxy.window = nil; proxy.original = nil
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class DelegateProxy: NSObject, NSWindowDelegate {
        weak var original: NSWindowDelegate?
        weak var window: NSWindow?
        weak var coordinator: ApplicationWindowCoordinator?
        init(coordinator: ApplicationWindowCoordinator) { self.coordinator = coordinator }
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard original?.windowShouldClose?(sender) != false else { return false }
            return coordinator?.shouldClose(sender) ?? true
        }
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (original?.responds(to: selector) ?? false)
        }
        override func forwardingTarget(for selector: Selector!) -> Any? {
            if original?.responds(to: selector) == true { return original }
            return super.forwardingTarget(for: selector)
        }
    }
}
