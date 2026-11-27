import WatchKit

@MainActor
final class RuntimeSupport: NSObject, WKExtendedRuntimeSessionDelegate {
    var onExpiration: (() -> Void)?
    private var session: WKExtendedRuntimeSession?

    static var configured: Bool {
        let modes = Bundle.main.object(forInfoDictionaryKey: "WKBackgroundModes") as? [String] ?? []
        // Only these frontmost / immediately startable session types use start().
        return !Set(modes).isDisjoint(with: ["self-care", "mindfulness", "physical-therapy"])
    }

    func start() {
        guard Self.configured, session == nil, WKApplication.shared().applicationState == .active else { return }
        let session = WKExtendedRuntimeSession()
        self.session = session
        session.delegate = self
        session.start()
    }

    func stop() {
        let ending = session
        session = nil
        ending?.invalidate()
    }

    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {}

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        Task { @MainActor in
            if session === extendedRuntimeSession { onExpiration?() }
        }
    }

    nonisolated func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession,
                                            didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                            error: Error?) {
        Task { @MainActor in
            guard session === extendedRuntimeSession else { return }
            session = nil
            onExpiration?()
        }
    }
}
