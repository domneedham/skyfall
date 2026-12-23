import SkyfallRemote
import SwiftUI
import UIKit

/// The Mac's screen under the fingers. Looking: pinch, drag, double-tap to
/// zoom. In control: tap clicks, a long press is a right click or begins a
/// drag, two fingers (or one, when not zoomed in) scroll.
struct MacScreen: UIViewRepresentable {
    let screen: VideoScreen
    let isInControl: Bool
    /// The part to fill the view with, in fractions of the display; nil for all.
    let focus: CGRect?
    /// The window in front, to outline; nil for none.
    let front: CGRect?
    let act: (PointerAction) -> Void
    let zoomed: (Bool) -> Void

    func makeUIView(context: Context) -> MacScreenView { MacScreenView(screen) }

    func updateUIView(_ view: MacScreenView, context: Context) {
        view.isInControl = isInControl
        view.act = act
        view.zoomed = zoomed
        view.pictureSize = screen.size
        view.focus = focus
        view.front = front
    }
}

final class MacScreenView: UIView, UIGestureRecognizerDelegate {
    var act: (PointerAction) -> Void = { _ in }
    var zoomed: (Bool) -> Void = { _ in }
    var isInControl = false {
        didSet {
            guard isInControl != oldValue else { return }
            doubleTap.isEnabled = !isInControl
            accessibilityHint = isInControl ? "Touches control the Mac." : "Pinch to zoom."
        }
    }
    var pictureSize: CGSize? {
        didSet {
            guard pictureSize != oldValue else { return }
            laidOut = .zero
            setNeedsLayout()
        }
    }

    var focus: CGRect? {
        didSet {
            guard focus != oldValue else { return }
            if focus == nil {
                rest = 1
                scale = 1
                place(animated: true)
            } else {
                show(animated: true)
            }
        }
    }

    var front: CGRect? { didSet { if front != oldValue { placeOutline() } } }
    private let outline = CAShapeLayer()

    private let screen: VideoScreen
    /// The zoom that shows the window, or 1: with it, one finger scrolls.
    private var rest: CGFloat = 1
    private var laidOut = CGSize.zero
    private var scale: CGFloat = 1
    private var offset = CGPoint.zero
    private let doubleTap = UITapGestureRecognizer()
    private var lastTap: (at: TimeInterval, place: CGPoint, count: Int) = (0, .zero, 0)
    private var pressStart = CGPoint.zero
    private var isDragging = false
    private var glide: Task<Void, Never>?

    init(_ screen: VideoScreen) {
        self.screen = screen
        super.init(frame: .zero)
        clipsToBounds = true
        isMultipleTouchEnabled = true
        layer.addSublayer(screen.layer)
        outline.fillColor = nil
        outline.lineWidth = 2
        outline.zPosition = 1
        layer.addSublayer(outline)
        isAccessibilityElement = true
        accessibilityLabel = "Your Mac\u{2019}s screen"
        accessibilityTraits = .allowsDirectInteraction

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        doubleTap.numberOfTapsRequired = 2
        doubleTap.addTarget(self, action: #selector(doubleTapped))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
        press.minimumPressDuration = 0.4
        press.delegate = self
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for recognizer in [tap, doubleTap, press, pan, pinch] { addGestureRecognizer(recognizer) }
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Place

    override func layoutSubviews() {
        super.layoutSubviews()
        // Another view may have taken it while the layout changed.
        if window != nil, screen.layer.superlayer !== layer { layer.addSublayer(screen.layer) }
        if focus != nil, laidOut != bounds.size { show() } else { place() }
        laidOut = bounds.size
    }

    private var fitted: CGSize {
        guard let size = pictureSize, size.width > 0, size.height > 0 else { return .zero }
        let fit = min(bounds.width / size.width, bounds.height / size.height)
        return CGSize(width: size.width * fit, height: size.height * fit)
    }

    /// Where the picture is, zoom included.
    private var frameOfPicture: CGRect {
        let size = CGSize(width: fitted.width * scale, height: fitted.height * scale)
        return CGRect(
            x: bounds.midX - size.width / 2 + offset.x, y: bounds.midY - size.height / 2 + offset.y,
            width: size.width, height: size.height
        )
    }

    /// Zoom to the window.
    private func show(animated: Bool = false) {
        guard let focus, fitted.width > 0, focus.width > 0, focus.height > 0 else { return }
        rest = min(max(min(bounds.width / (focus.width * fitted.width), bounds.height / (focus.height * fitted.height)), 1), 8)
        scale = rest
        offset = CGPoint(x: (0.5 - focus.midX) * fitted.width * scale, y: (0.5 - focus.midY) * fitted.height * scale)
        place(animated: animated)
    }

    private func place(animated: Bool = false) {
        // Never past the edge of the picture.
        let x = max(0, (fitted.width * scale - bounds.width) / 2), y = max(0, (fitted.height * scale - bounds.height) / 2)
        offset = CGPoint(x: min(max(offset.x, -x), x), y: min(max(offset.y, -y), y))
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        screen.layer.frame = frameOfPicture
        CATransaction.commit()
        placeOutline()
    }

    private func placeOutline() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let picture = frameOfPicture
        outline.strokeColor = tintColor.cgColor
        outline.path = front.map { front in
            let frame = CGRect(
                x: picture.minX + front.minX * picture.width, y: picture.minY + front.minY * picture.height,
                width: front.width * picture.width, height: front.height * picture.height
            )
            return UIBezierPath(roundedRect: frame, cornerRadius: 5).cgPath
        }
        CATransaction.commit()
    }

    /// Fractions of the Mac's display; nil beside the picture.
    private func spot(_ point: CGPoint, clamped: Bool = false) -> (x: Double, y: Double)? {
        let frame = frameOfPicture
        guard frame.width > 0, frame.height > 0, clamped || frame.contains(point) else { return nil }
        return (min(max((point.x - frame.minX) / frame.width, 0), 1), min(max((point.y - frame.minY) / frame.height, 0), 1))
    }

    private func zoom(to new: CGFloat, around point: CGPoint, animated: Bool = false) {
        let new = min(max(new, 1), 8)
        let centre = CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY)
        let change = new / scale
        offset = CGPoint(x: centre.x - (centre.x - offset.x) * change, y: centre.y - (centre.y - offset.y) * change)
        scale = new
        place(animated: animated)
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        glide?.cancel()
    }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        // On a wide display, as far as the height is filled.
        let full = fitted.height > 0 ? max(2.5, bounds.height / fitted.height) : 2.5
        zoom(to: scale > 1 ? 1 : full, around: tap.location(in: self), animated: true)
        zoomed(scale > 1.3)
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: self)
        guard isInControl, let spot = spot(point) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let follows = now - lastTap.at < 0.4 && hypot(point.x - lastTap.place.x, point.y - lastTap.place.y) < 24
        lastTap = (now, point, follows ? lastTap.count % 3 + 1 : 1)
        act(.click(x: spot.x, y: spot.y, count: lastTap.count))
        ripple(at: point)
    }

    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        guard isInControl else { return }
        let point = press.location(in: self)
        switch press.state {
        case .began:
            pressStart = point
            isDragging = false
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            if !isDragging {
                guard hypot(point.x - pressStart.x, point.y - pressStart.y) > 10, let start = spot(pressStart) else { return }
                isDragging = true
                act(.down(x: start.x, y: start.y))
            }
            if let spot = spot(point, clamped: true) { act(.drag(x: spot.x, y: spot.y)) }
        case .ended, .cancelled, .failed:
            if isDragging, let spot = spot(point, clamped: true) {
                act(.up(x: spot.x, y: spot.y))
            } else if press.state == .ended, let spot = spot(pressStart) {
                act(.rightClick(x: spot.x, y: spot.y))
                ripple(at: pressStart)
            }
            isDragging = false
        default: break
        }
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let move = pan.translation(in: self)
        pan.setTranslation(.zero, in: self)
        guard isInControl, pan.numberOfTouches == 2 || scale <= rest * 1.01 || isScrolling else {
            offset = CGPoint(x: offset.x + move.x, y: offset.y + move.y)
            return place()
        }
        let point = pan.location(in: self)
        switch pan.state {
        case .began, .changed:
            if pan.state == .began { scrollPoint = point }
            isScrolling = true
            scroll(move)
        default:
            isScrolling = false
            coast(pan.velocity(in: self))
        }
    }

    private var isScrolling = false
    /// Stays with the window where the finger began.
    private var scrollPoint = CGPoint.zero

    private func scroll(_ move: CGPoint) {
        guard let spot = spot(scrollPoint), move != .zero else { return }
        let height = frameOfPicture.height
        act(.scroll(x: spot.x, y: spot.y, dx: move.x / height, dy: move.y / height))
    }

    /// Runs out after the finger has left, as lists on the phone do.
    private func coast(_ velocity: CGPoint) {
        guard hypot(velocity.x, velocity.y) > 250 else { return }
        glide = Task { [weak self] in
            var velocity = velocity
            while hypot(velocity.x, velocity.y) > 30, !Task.isCancelled, let self, self.isInControl {
                self.scroll(CGPoint(x: velocity.x / 60, y: velocity.y / 60))
                velocity = CGPoint(x: velocity.x * 0.95, y: velocity.y * 0.95)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        zoom(to: scale * pinch.scale, around: pinch.location(in: self))
        pinch.scale = 1
        if pinch.state == .ended || pinch.state == .cancelled { zoomed(scale > 1.3) }
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer is UILongPressGestureRecognizer ? isInControl : super.gestureRecognizerShouldBegin(recognizer)
    }

    private func ripple(at point: CGPoint) {
        let dot = UIView(frame: CGRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36))
        dot.layer.cornerRadius = 18
        dot.backgroundColor = tintColor.withAlphaComponent(0.45)
        dot.isUserInteractionEnabled = false
        addSubview(dot)
        dot.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        UIView.animate(withDuration: 0.35) {
            dot.transform = .identity
            dot.alpha = 0
        } completion: { _ in dot.removeFromSuperview() }
    }
}
