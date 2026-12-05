import MetalKit
import RFBKit
import SwiftUI
import UIKit

struct RemoteScreen: UIViewControllerRepresentable {
    let controller: SessionController
    let framebuffer: Framebuffer
    let inputMode: InputMode
    let viewOnly: Bool
    let isKeyboardVisible: Bool
    let latchedModifiers: Set<ModifierKey>
    let cursor: CursorImage?
    let showsArrow: Bool

    func makeUIViewController(context: Context) -> RemoteScreenViewController {
        let screen = RemoteScreenViewController(controller: controller)
        controller.screen = screen
        return screen
    }

    func updateUIViewController(_ screen: RemoteScreenViewController, context: Context) {
        screen.apply(
            framebuffer: framebuffer,
            inputMode: inputMode,
            viewOnly: viewOnly,
            keyboardVisible: isKeyboardVisible,
            latched: latchedModifiers,
            cursor: cursor,
            showsArrow: showsArrow
        )
    }
}

/// Shows the remote screen with pinch-to-zoom and turns touches into mouse and keyboard input.
///
/// Coordinates: `canvas` is as large as the remote screen at zoom 1, so a location in `canvas`
/// is a remote pixel. The Metal view sits behind the transparent scroll view and draws the
/// framebuffer wherever `canvas` currently is.
final class RemoteScreenViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let controller: SessionController
    private let metalView = MTKView(frame: .zero, device: nil)
    private var renderer: FramebufferRenderer?
    private let scrollView = UIScrollView()
    private let canvas = UIView()
    private let keyInput = KeyInputView()
    private let extraKeys = ExtraKeysBar()

    private var framebuffer: Framebuffer?
    private var screenSize = CGSize.zero
    private var inputMode = InputMode.touch
    private var viewOnly = false
    private var cursorImage: CursorImage?
    private var showsArrow = false
    private var lastBoundsSize = CGSize.zero

    private var pointer = CGPoint.zero
    private var buttons: PointerButtons = []
    private var lastTap: (point: CGPoint, time: CFTimeInterval)?
    private var dragAnchor: CGPoint?
    private var scrollRemainder = CGPoint.zero
    private var twoFingerIntent = TwoFingerIntent.undecided
    private var twoFingerStartDistance: CGFloat = 0
    private var pressedKeys: [UIKeyboardHIDUsage: UInt32] = [:]

    private enum TwoFingerIntent {
        case undecided, scroll, zoom
    }

    private lazy var tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    private lazy var twoFingerTapRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        recognizer.numberOfTouchesRequired = 2
        return recognizer
    }()
    private lazy var longPressRecognizer: UILongPressGestureRecognizer = {
        let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        recognizer.minimumPressDuration = 0.35
        recognizer.allowableMovement = 12
        return recognizer
    }()
    private lazy var twoFingerPanRecognizer: UIPanGestureRecognizer = {
        let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        recognizer.minimumNumberOfTouches = 2
        recognizer.maximumNumberOfTouches = 2
        recognizer.delegate = self
        return recognizer
    }()
    private lazy var trackpadPanRecognizer: UIPanGestureRecognizer = {
        let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handleTrackpadPan(_:)))
        recognizer.maximumNumberOfTouches = 1
        return recognizer
    }()

    init(controller: SessionController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        renderer = FramebufferRenderer(view: metalView)
        metalView.isUserInteractionEnabled = false
        metalView.translatesAutoresizingMaskIntoConstraints = false

        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delaysContentTouches = false
        scrollView.panGestureRecognizer.maximumNumberOfTouches = 1
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.accessibilityLabel = String(localized: "Remote screen")
        scrollView.addSubview(canvas)

        keyInput.accessory = extraKeys
        keyInput.onText = { [weak self] text in self?.controller.typeText(text) }
        keyInput.onBackspace = { [weak self] in self?.controller.pressKey(KeySym.backspace) }
        keyInput.onPresses = { [weak self] presses, isDown in self?.handlePresses(presses, isDown: isDown) ?? false }
        keyInput.onResign = { [weak self] in
            guard let self, keyInput.wantsKeyboard else { return }
            keyInput.wantsKeyboard = false
            controller.isKeyboardVisible = false
        }
        extraKeys.onKey = { [weak self] keysym in self?.controller.pressKey(keysym) }
        extraKeys.onModifier = { [weak self] modifier in self?.controller.toggleLatched(modifier) }
        extraKeys.onDismiss = { [weak self] in self?.controller.isKeyboardVisible = false }

        view.addSubview(metalView)
        view.addSubview(scrollView)
        view.addSubview(keyInput)
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        NSLayoutConstraint.activate([
            metalView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            metalView.topAnchor.constraint(equalTo: view.topAnchor),
            metalView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])

        tapRecognizer.require(toFail: twoFingerTapRecognizer)
        for recognizer in [tapRecognizer, twoFingerTapRecognizer, longPressRecognizer, twoFingerPanRecognizer, trackpadPanRecognizer] {
            scrollView.addGestureRecognizer(recognizer)
        }
        configureGestures()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !keyInput.isFirstResponder {
            becomeFirstResponder()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        releaseAllKeys()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard scrollView.bounds.size != lastBoundsSize else { return }
        let wasFitted = abs(scrollView.zoomScale - scrollView.minimumZoomScale) < 0.001
        lastBoundsSize = scrollView.bounds.size
        updateZoomLimits(fit: wasFitted)
    }

    // MARK: State from SwiftUI

    func apply(
        framebuffer: Framebuffer,
        inputMode: InputMode,
        viewOnly: Bool,
        keyboardVisible: Bool,
        latched: Set<ModifierKey>,
        cursor: CursorImage?,
        showsArrow: Bool
    ) {
        if self.framebuffer !== framebuffer {
            self.framebuffer?.setObserver(nil)
            self.framebuffer = framebuffer
            renderer?.framebuffer = framebuffer
            framebuffer.setObserver { [weak self] in
                Task { @MainActor in self?.metalView.setNeedsDisplay() }
            }
            framebufferDidResize()
        }
        if self.inputMode != inputMode || self.viewOnly != viewOnly {
            self.inputMode = inputMode
            self.viewOnly = viewOnly
            configureGestures()
        }
        if cursor != cursorImage || showsArrow != self.showsArrow {
            cursorImage = cursor
            self.showsArrow = showsArrow
            renderer?.setCursor(showsArrow ? .arrow : cursor)
            updateRenderer()
        }
        extraKeys.setLatched(latched)
        if keyboardVisible, !keyInput.isFirstResponder {
            keyInput.wantsKeyboard = true
            keyInput.becomeFirstResponder()
        } else if !keyboardVisible, keyInput.wantsKeyboard || keyInput.isFirstResponder {
            keyInput.wantsKeyboard = false
            keyInput.resignFirstResponder()
            becomeFirstResponder()
        }
    }

    func framebufferDidResize() {
        guard let size = framebuffer?.size, size.width > 0, size.height > 0 else { return }
        let newSize = CGSize(width: size.width, height: size.height)
        if newSize != screenSize {
            screenSize = newSize
            scrollView.zoomScale = 1
            canvas.frame = CGRect(origin: .zero, size: newSize)
            scrollView.contentSize = newSize
            pointer = CGPoint(x: newSize.width / 2, y: newSize.height / 2)
            updateZoomLimits(fit: true)
        }
        metalView.setNeedsDisplay()
    }

    func zoomToFit() {
        scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
    }

    /// Fills the view, cropping the longer side. In portrait this shows the full height of a
    /// landscape screen and lets you pan sideways.
    func zoomToFill() {
        guard screenSize.width > 0, screenSize.height > 0 else { return }
        let bounds = scrollView.bounds.size
        let fill = max(bounds.width / screenSize.width, bounds.height / screenSize.height)
        scrollView.setZoomScale(min(fill, scrollView.maximumZoomScale), animated: true)
    }

    func releaseAllKeys() {
        for keysym in pressedKeys.values {
            controller.sendKey(keysym, down: false)
        }
        pressedKeys = [:]
        if !buttons.isEmpty {
            buttons = []
            sendPointer()
        }
    }

    // MARK: Zoom and drawing

    private func updateZoomLimits(fit: Bool) {
        guard screenSize.width > 0, scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
        let bounds = scrollView.bounds.size
        let fitScale = min(bounds.width / screenSize.width, bounds.height / screenSize.height)
        scrollView.minimumZoomScale = fitScale
        scrollView.maximumZoomScale = max(fitScale * 4, 2)
        if fit || scrollView.zoomScale < fitScale {
            scrollView.zoomScale = fitScale
        }
        centerContent()
        updateRenderer()
    }

    private func centerContent() {
        let bounds = scrollView.bounds.size
        let content = scrollView.contentSize
        let horizontal = max(0, (bounds.width - content.width) / 2)
        let vertical = max(0, (bounds.height - content.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    private func updateRenderer() {
        guard let renderer, screenSize.width > 0 else { return }
        let screenRect = scrollView.convert(canvas.frame, to: metalView)
        let pointsPerPixel = screenRect.width / screenSize.width
        renderer.screenRect = screenRect
        renderer.pixelScale = pointsPerPixel * metalView.contentScaleFactor
        if let cursor = showsArrow ? CursorImage.arrow : cursorImage {
            // The arrow keeps its size on screen. A server cursor scales with the remote screen but
            // stays visible when a large screen is zoomed far out.
            let cursorScale = showsArrow ? 1 / CGFloat(CursorImage.arrowScale) : max(pointsPerPixel, 0.6)
            renderer.cursorRect = CGRect(
                x: screenRect.minX + pointer.x * pointsPerPixel - CGFloat(cursor.hotspotX) * cursorScale,
                y: screenRect.minY + pointer.y * pointsPerPixel - CGFloat(cursor.hotspotY) * cursorScale,
                width: CGFloat(cursor.width) * cursorScale,
                height: CGFloat(cursor.height) * cursorScale
            )
        } else {
            renderer.cursorRect = nil
        }
        metalView.setNeedsDisplay()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        updateRenderer()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateRenderer()
    }

    // MARK: Pointer

    private func configureGestures() {
        let trackpad = inputMode == .trackpad && !viewOnly
        trackpadPanRecognizer.isEnabled = trackpad
        scrollView.panGestureRecognizer.isEnabled = !trackpad
        updateRenderer()
    }

    private func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), max(screenSize.width - 1, 0)),
            y: min(max(point.y, 0), max(screenSize.height - 1, 0))
        )
    }

    private func sendPointer(adding extra: PointerButtons = []) {
        controller.sendPointer(x: Int(pointer.x), y: Int(pointer.y), buttons: buttons.union(extra))
    }

    private func movePointer(to point: CGPoint) {
        pointer = clamp(point)
        sendPointer()
        updateRenderer()
    }

    private func click(_ button: PointerButtons) {
        sendPointer(adding: button)
        sendPointer()
    }

    /// Trackpad-style movement: the finger's on-screen distance, with some acceleration.
    private func movePointer(by translation: CGPoint, velocity: CGPoint) {
        let pointsPerPixel = max(scrollView.zoomScale, 0.0001)
        let gain = 1 + min(hypot(velocity.x, velocity.y) / 1000, 1.5)
        movePointer(to: CGPoint(
            x: pointer.x + translation.x * gain / pointsPerPixel,
            y: pointer.y + translation.y * gain / pointsPerPixel
        ))
        keepPointerVisible()
    }

    private func keepPointerVisible() {
        let location = canvas.convert(pointer, to: scrollView)
        let visible = scrollView.bounds.insetBy(dx: 48, dy: 48)
        var offset = scrollView.contentOffset
        if location.x < visible.minX { offset.x -= visible.minX - location.x }
        if location.x > visible.maxX { offset.x += location.x - visible.maxX }
        if location.y < visible.minY { offset.y -= visible.minY - location.y }
        if location.y > visible.maxY { offset.y += location.y - visible.maxY }
        let inset = scrollView.contentInset
        offset.x = min(max(offset.x, -inset.left), max(-inset.left, scrollView.contentSize.width - scrollView.bounds.width + inset.right))
        offset.y = min(max(offset.y, -inset.top), max(-inset.top, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom))
        if offset != scrollView.contentOffset {
            scrollView.setContentOffset(offset, animated: false)
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, !viewOnly else { return }
        if inputMode == .touch {
            var point = clamp(recognizer.location(in: canvas))
            let now = CACurrentMediaTime()
            // A double tap rarely lands on the same pixel twice; reuse the first point so the
            // remote side sees a double click.
            if let last = lastTap, now - last.time < 0.45,
               hypot(point.x - last.point.x, point.y - last.point.y) * scrollView.zoomScale < 24 {
                point = last.point
            }
            lastTap = (point, now)
            pointer = point
            sendPointer()
        }
        click(.left)
        updateRenderer()
    }

    @objc private func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, !viewOnly else { return }
        if inputMode == .touch {
            pointer = clamp(recognizer.location(in: canvas))
            sendPointer()
        }
        click(.right)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        updateRenderer()
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard !viewOnly else { return }
        switch recognizer.state {
        case .began:
            if inputMode == .touch {
                pointer = clamp(recognizer.location(in: canvas))
            }
            dragAnchor = recognizer.location(in: view)
            buttons.insert(.left)
            sendPointer()
            updateRenderer()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            followDrag(recognizer)
        case .ended:
            followDrag(recognizer)
            fallthrough
        default:
            buttons.remove(.left)
            sendPointer()
            dragAnchor = nil
        }
    }

    private func followDrag(_ recognizer: UILongPressGestureRecognizer) {
        if inputMode == .touch {
            movePointer(to: recognizer.location(in: canvas))
        } else if let anchor = dragAnchor {
            let location = recognizer.location(in: view)
            dragAnchor = location
            movePointer(by: CGPoint(x: location.x - anchor.x, y: location.y - anchor.y), velocity: .zero)
        }
    }

    @objc private func handleTrackpadPan(_ recognizer: UIPanGestureRecognizer) {
        // The last bit of movement can arrive with `.ended`.
        guard [.began, .changed, .ended].contains(recognizer.state) else { return }
        let translation = recognizer.translation(in: view)
        recognizer.setTranslation(.zero, in: view)
        movePointer(by: translation, velocity: recognizer.velocity(in: view))
    }

    /// Two fingers either pinch (zoom, handled by the scroll view) or move together (mouse wheel).
    /// The first clear movement decides which one for the rest of the gesture.
    @objc private func handleTwoFingerPan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            twoFingerIntent = .undecided
            scrollRemainder = .zero
            twoFingerStartDistance = touchDistance(recognizer)
        case .changed:
            if twoFingerIntent == .undecided {
                let translation = recognizer.translation(in: view)
                if twoFingerStartDistance > 0, abs(touchDistance(recognizer) / twoFingerStartDistance - 1) > 0.1 {
                    twoFingerIntent = .zoom
                } else if hypot(translation.x, translation.y) > 12 {
                    twoFingerIntent = .scroll
                    // Cancel the scroll view's pinch so the view stays put while scrolling.
                    scrollView.pinchGestureRecognizer?.isEnabled = false
                    scrollView.pinchGestureRecognizer?.isEnabled = true
                    if inputMode == .touch {
                        movePointer(to: recognizer.location(in: canvas))
                    }
                }
            }
            guard twoFingerIntent == .scroll, !viewOnly else { return }
            let translation = recognizer.translation(in: view)
            recognizer.setTranslation(.zero, in: view)
            scrollRemainder.x += translation.x
            scrollRemainder.y += translation.y
            emitWheelSteps()
        default:
            twoFingerIntent = .undecided
        }
    }

    /// Natural scrolling: content follows the fingers, so fingers moving up scroll down.
    private func emitWheelSteps() {
        let step: CGFloat = 14
        while scrollRemainder.y <= -step { click(.wheelDown); scrollRemainder.y += step }
        while scrollRemainder.y >= step { click(.wheelUp); scrollRemainder.y -= step }
        while scrollRemainder.x <= -step { click(.wheelRight); scrollRemainder.x += step }
        while scrollRemainder.x >= step { click(.wheelLeft); scrollRemainder.x -= step }
    }

    private func touchDistance(_ recognizer: UIGestureRecognizer) -> CGFloat {
        guard recognizer.numberOfTouches >= 2 else { return 0 }
        let first = recognizer.location(ofTouch: 0, in: view)
        let second = recognizer.location(ofTouch: 1, in: view)
        return hypot(first.x - second.x, first.y - second.y)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === twoFingerPanRecognizer && other === scrollView.pinchGestureRecognizer
    }

    // MARK: Hardware keyboard

    override var canBecomeFirstResponder: Bool { true }

    /// Without an explicit empty input view, UIKit shows the software keyboard for this
    /// responder whenever focus returns to it, for example after a toolbar menu closes.
    /// UIKit uses this for `keyInput` too, since that subview has no input view of its own,
    /// so it is nil while the keyboard is wanted.
    private let noKeyboard = UIView(frame: .zero)
    override var inputView: UIView? { keyInput.wantsKeyboard ? nil : noKeyboard }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handlePresses(presses, isDown: true) {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handlePresses(presses, isDown: false) {
            super.pressesEnded(presses, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handlePresses(presses, isDown: false) {
            super.pressesCancelled(presses, with: event)
        }
    }

    private func handlePresses(_ presses: Set<UIPress>, isDown: Bool) -> Bool {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            handled = true
            if isDown {
                guard let keysym = HardwareKeyMap.keysym(for: key, flavor: controller.flavor) else { continue }
                pressedKeys[key.keyCode] = keysym
                controller.sendKey(keysym, down: true)
            } else if let keysym = pressedKeys.removeValue(forKey: key.keyCode) {
                controller.sendKey(keysym, down: false)
            }
        }
        return handled
    }
}

