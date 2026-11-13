import Observation
import RFBKit
import SwiftUI
import UIKit

/// Runs one remote session: connection state, credentials, input and clipboard.
@Observable
final class SessionController {
    enum Phase: Equatable {
        case connecting
        case connected
        case waitingForCredentials
        case failed(String)
        case closed
    }

    struct CredentialRequest: Equatable {
        var kind: CredentialKind
        var rejected: Bool
        /// Counts refusals, so the sheet can clear the password after each one.
        var attempt: Int
    }

    private(set) var computer: SavedComputer
    private(set) var phase: Phase = .connecting
    /// Set while the login sheet is up. It stays up during the attempt and closes on success.
    private(set) var credentialRequest: CredentialRequest?
    private(set) var isCheckingCredentials = false
    private(set) var info: ServerInfo?
    private(set) var session: RFBSession?
    private(set) var cursor: CursorImage?
    /// Set once the server sends a cursor shape, even an empty one.
    private(set) var serverSendsCursor = false
    /// Modifiers tapped on the extra keys bar, applied to the next key.
    var latchedModifiers: Set<ModifierKey> = []
    var inputMode: InputMode
    var viewOnly: Bool
    var isKeyboardVisible = false
    /// Short confirmation shown over the session, such as "Text pasted".
    private(set) var notice: String?

    @ObservationIgnored weak var screen: RemoteScreenViewController?
    @ObservationIgnored private let store: ComputerStore
    @ObservationIgnored private var username: String
    @ObservationIgnored private var password: String
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundedAt: Date?
    @ObservationIgnored private var resumedAt: Date?
    @ObservationIgnored private var rememberOnSuccess = false

    init(computer: SavedComputer, store: ComputerStore) {
        self.computer = computer
        self.store = store
        inputMode = computer.inputMode
        viewOnly = computer.viewOnly
        username = computer.username
        password = PasswordVault.password(for: computer.id) ?? ""
    }

    var flavor: ServerFlavor { info?.flavor ?? .standard }
    var isMac: Bool { flavor == .apple }
    /// False for a Quick Connect session, which keeps no screenshot and no saved password.
    var isSaved: Bool { store.computers.contains { $0.id == computer.id } }

    /// Trackpad mode needs a visible pointer. Servers that send cursor shapes send an empty one when they
    /// draw the pointer themselves or hide it on purpose, so they only get the arrow if they never send one.
    /// macOS leaves the pointer out of the screen image, so a Mac gets it whenever the shape is empty.
    var showsArrow: Bool {
        guard inputMode == .trackpad, !viewOnly else { return false }
        return isMac ? cursor == nil : !serverSendsCursor
    }

    // MARK: Lifecycle

    func connect() {
        eventsTask?.cancel()
        session?.disconnect()
        phase = .connecting
        cursor = nil
        serverSendsCursor = false

        let session = RFBSession(configuration: RFBConfiguration(
            endpoint: computer.endpoint,
            username: username,
            password: password,
            quality: computer.quality
        ))
        self.session = session
        eventsTask = Task { [weak self] in
            for await event in session.events {
                guard let self, self.session === session else { return }
                self.handle(event)
            }
        }
        session.connect()
    }

    /// Ends the session for good, keeping a screenshot for the computer list.
    func close() {
        saveThumbnail()
        credentialRequest = nil
        phase = .closed
        eventsTask?.cancel()
        session?.disconnect()
    }

    func submitCredentials(username: String, password: String, remember: Bool) {
        self.username = username
        self.password = password
        rememberOnSuccess = remember && isSaved
        if !remember {
            PasswordVault.setPassword(nil, for: computer.id)
        }
        isCheckingCredentials = true
        connect()
    }

    var credentialDefaults: (username: String, password: String) {
        (username, password)
    }

    func scenePhaseChanged(to scenePhase: ScenePhase) {
        switch scenePhase {
        case .background:
            backgroundedAt = .now
            saveThumbnail()
            session?.setPaused(true)
        case .active:
            defer { backgroundedAt = nil }
            guard backgroundedAt != nil else { return }
            resumedAt = .now
            switch phase {
            case .connected: session?.setPaused(false)
            case .failed: connect()
            default: break
            }
        default:
            break
        }
    }

    private func handle(_ event: RFBSessionEvent) {
        switch event {
        case .connecting, .authenticating:
            phase = .connecting
        case .connected(let info):
            self.info = info
            phase = .connected
            credentialRequest = nil
            isCheckingCredentials = false
            if rememberOnSuccess {
                rememberOnSuccess = false
                computer.username = username
                store.save(computer)
                PasswordVault.setPassword(password, for: computer.id)
            }
            store.markConnected(computer.id)
        case .resized:
            screen?.framebufferDidResize()
        case .cursorChanged(let cursor):
            serverSendsCursor = true
            self.cursor = cursor?.hasVisiblePixels == true ? cursor : nil
        case .desktopNameChanged(let name):
            info?.name = name
        case .clipboard(let text):
            guard !text.isEmpty else { return }
            UIPasteboard.general.string = text
            show(String(localized: "Copied from \(computer.name)"))
        case .bell:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .disconnected(let error):
            guard phase != .closed else { return }
            isCheckingCredentials = false
            switch error {
            case nil:
                phase = .closed
            case .credentialsRequired(let kind)?:
                credentialRequest = CredentialRequest(kind: kind, rejected: false, attempt: 0)
                phase = .waitingForCredentials
            case .authenticationFailed?:
                let kind = credentialRequest?.kind ?? (isMac || !username.isEmpty ? .usernameAndPassword : .password)
                credentialRequest = CredentialRequest(kind: kind, rejected: true, attempt: (credentialRequest?.attempt ?? 0) + 1)
                phase = .waitingForCredentials
            case let error?:
                // iOS often drops the socket while the app is suspended, and the error only arrives
                // after the app comes back. Reconnect once instead of showing it.
                if let resumedAt, Date.now.timeIntervalSince(resumedAt) < 5 {
                    self.resumedAt = nil
                    connect()
                    return
                }
                saveThumbnail()
                credentialRequest = nil
                phase = .failed(Self.describe(error))
            }
        }
    }

    private func saveThumbnail() {
        guard isSaved, phase == .connected, let image = session?.framebuffer.makeImage(maxDimension: 900) else { return }
        store.setThumbnail(image, for: computer.id)
    }

    // MARK: Input

    func sendPointer(x: Int, y: Int, buttons: PointerButtons) {
        guard !viewOnly else { return }
        session?.sendPointer(x: x, y: y, buttons: buttons)
    }

    func sendKey(_ keysym: UInt32, down: Bool) {
        guard !viewOnly else { return }
        session?.sendKey(keysym, down: down)
    }

    /// Presses a key with the given modifiers plus any latched on the extra keys bar.
    func pressKey(_ keysym: UInt32, modifiers: Set<ModifierKey> = []) {
        let all = modifiers.union(latchedModifiers)
        let modifierKeys = ModifierKey.allCases.filter(all.contains).map { $0.keysym(for: flavor) }
        modifierKeys.forEach { sendKey($0, down: true) }
        sendKey(keysym, down: true)
        sendKey(keysym, down: false)
        modifierKeys.reversed().forEach { sendKey($0, down: false) }
        latchedModifiers = []
    }

    func toggleLatched(_ modifier: ModifierKey) {
        if latchedModifiers.contains(modifier) {
            latchedModifiers.remove(modifier)
        } else {
            latchedModifiers.insert(modifier)
        }
    }

    /// Text from the on-screen keyboard.
    func typeText(_ text: String) {
        for scalar in text.unicodeScalars {
            pressKey(KeySym.forCharacter(scalar))
        }
    }

    /// Types pasted text into the remote computer. Works everywhere, including macOS, which
    /// ignores the RFB clipboard messages.
    func pasteByTyping(_ text: String) {
        guard !text.isEmpty else { return }
        let scalars = Array(text.unicodeScalars)
        Task {
            // Long texts go in small batches so slower servers keep every keystroke.
            for chunk in stride(from: 0, to: scalars.count, by: 64) {
                for scalar in scalars[chunk..<min(chunk + 64, scalars.count)] {
                    let keysym = KeySym.forCharacter(scalar)
                    sendKey(keysym, down: true)
                    sendKey(keysym, down: false)
                }
                try? await Task.sleep(for: .milliseconds(15))
            }
        }
        show(String(localized: "Text pasted"))
    }

    /// Sends the iPhone clipboard to the server's clipboard (Linux, Windows, Raspberry Pi).
    func sendClipboard() {
        guard UIPasteboard.general.hasStrings else {
            show(String(localized: "The clipboard is empty"))
            return
        }
        // Reading asks the user first; nil means they said no.
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        session?.sendClipboard(text)
        show(String(localized: "Clipboard sent"))
    }

    func show(_ message: String) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    private static func describe(_ error: RFBError) -> String {
        switch error {
        case .connectionFailed(let detail):
            String(localized: "Could not reach the computer (\(detail)). Check that it is on and that screen sharing is enabled.")
        case .connectionClosed:
            String(localized: "The computer closed the connection.")
        case .timeout:
            String(localized: "The computer did not answer in time.")
        case .serverRefused(let reason):
            String(localized: "The computer refused the connection: \(reason)")
        case .unsupportedSecurityTypes:
            String(localized: "This server asks for a login method FastScreen does not support yet.")
        default:
            error.localizedDescription
        }
    }
}
