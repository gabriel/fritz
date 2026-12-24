import AppKit
import SwiftUI

/// Repeating motion for running steps. Core Animation draws it outside the app, while a SwiftUI
/// timeline would redraw the whole window for every frame of a long run.
struct OrchestrationMotion: NSViewRepresentable {
    enum Style {
        /// A highlight that circles a closed outline.
        case sweep
        /// A dash that travels from the start of a line to its end.
        case pulse
    }

    let style: Style
    let lineWidth: CGFloat
    let path: (CGRect) -> Path

    func makeNSView(context _: Context) -> OrchestrationMotionView { OrchestrationMotionView(style: style) }

    func updateNSView(_ view: OrchestrationMotionView, context: Context) {
        view.update(color: Color.accentColor.resolve(in: context.environment).cgColor, lineWidth: lineWidth, path: path)
    }
}

final class OrchestrationMotionView: NSView {
    private let style: OrchestrationMotion.Style
    private let line = CAShapeLayer()
    private let highlight = CAGradientLayer()
    private var path: (CGRect) -> Path = { _ in Path() }

    init(style: OrchestrationMotion.Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        line.fillColor = nil
        line.lineCap = .round
        if style == .sweep {
            highlight.type = .conic
            highlight.startPoint = CGPoint(x: 0.5, y: 0.5)
            highlight.endPoint = CGPoint(x: 1, y: 0.5)
            highlight.colors = [CGColor.clear, CGColor.clear, CGColor.black, CGColor.clear]
            line.mask = highlight
        }
        layer?.addSublayer(line)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    func update(color: CGColor, lineWidth: CGFloat, path: @escaping (CGRect) -> Path) {
        self.path = path
        withoutActions {
            line.strokeColor = color
            line.lineWidth = lineWidth
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        withoutActions {
            line.frame = bounds
            line.path = path(bounds).cgPath
            // The turning gradient must cover the corners at every angle.
            let side = hypot(bounds.width, bounds.height)
            highlight.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            highlight.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Core Animation drops animations when a layer leaves its window.
        if window != nil { animate() }
    }

    private func animate() {
        switch style {
        case .sweep:
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = 2 * Double.pi
            highlight.add(repeating(turn, duration: 2.4), forKey: "motion")
        case .pulse:
            let head = CABasicAnimation(keyPath: "strokeEnd")
            head.fromValue = 0
            head.toValue = 1
            let tail = CAKeyframeAnimation(keyPath: "strokeStart")
            tail.values = [0, 0, 0.82]
            tail.keyTimes = [0, 0.18, 1]
            line.add(repeating(head, duration: 1.4), forKey: "head")
            line.add(repeating(tail, duration: 1.4), forKey: "tail")
        }
    }

    private func repeating(_ animation: CAAnimation, duration: CFTimeInterval) -> CAAnimation {
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
