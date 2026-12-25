import UIKit

final class CustomCanvasBenchViewController: UIViewController {
    private let canvasView = BenchCanvasView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Canvas Bench"
        view.backgroundColor = .black
        BenchOracle.shared.markVisited("canvas_text_stage")

        canvasView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(canvasView)
        NSLayoutConstraint.activate([
            canvasView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            canvasView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }
}

private final class BenchCanvasView: UIView {
    enum Stage {
        case textCanvas      // Drawn text CTA, zero AX (exercises Vision OCR fallback)
        case pureGraphic     // Zero text, glowing emblem at 3x5 zone 7 (exercises blind grid)
        case cleared
    }

    private var stage: Stage = .textCanvas
    private var pulsePhase: CGFloat = 0
    private var displayLink: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.08, green: 0.10, blue: 0.16, alpha: 1.0)
        isAccessibilityElement = false
        accessibilityElements = []
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFramesPerSecond = 20
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        displayLink?.invalidate()
    }

    @objc private func tick() {
        pulsePhase += 0.12
        setNeedsDisplay()
    }

    private func textButtonRect() -> CGRect {
        let w = bounds.width * 0.68
        let h: CGFloat = 64
        return CGRect(x: (bounds.width - w) / 2, y: bounds.height * 0.46, width: w, height: h)
    }

    private func graphicTargetRect() -> CGRect {
        // Center-middle region matching row 2, col 1 of the 3x5 safe grid
        let size: CGFloat = 112
        return CGRect(x: (bounds.width - size) / 2, y: bounds.height * 0.44, width: size, height: size)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let glow = 0.5 + 0.5 * sin(pulsePhase)

        switch stage {
        case .textCanvas:
            let btnRect = textButtonRect()
            let path = UIBezierPath(roundedRect: btnRect, cornerRadius: 16)
            UIColor(red: 0.15, green: 0.45 + 0.1 * glow, blue: 0.92, alpha: 1.0).setFill()
            path.fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 22),
                .foregroundColor: UIColor.white
            ]
            let title: NSString = "START STAGE"
            let sz = title.size(withAttributes: attrs)
            title.draw(at: CGPoint(x: btnRect.midX - sz.width / 2, y: btnRect.midY - sz.height / 2), withAttributes: attrs)

        case .pureGraphic:
            // Intentionally ZERO text so Vision OCR yields 0 boxes -> exercises 3x5 blind grid!
            let target = graphicTargetRect()
            let halo = target.insetBy(dx: -12 * glow, dy: -12 * glow)
            ctx.setFillColor(UIColor(red: 0.95, green: 0.55, blue: 0.15, alpha: 0.28).cgColor)
            ctx.fillEllipse(in: halo)
            ctx.setFillColor(UIColor(red: 0.98, green: 0.62, blue: 0.18, alpha: 1.0).cgColor)
            ctx.fillEllipse(in: target)
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: target.insetBy(dx: 30, dy: 30))

        case .cleared:
            ctx.setFillColor(UIColor(red: 0.06, green: 0.36, blue: 0.22, alpha: 1.0).cgColor)
            ctx.fill(bounds)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 26),
                .foregroundColor: UIColor.white
            ]
            let done: NSString = "STAGE CLEARED"
            let sz = done.size(withAttributes: attrs)
            done.draw(at: CGPoint(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2), withAttributes: attrs)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pt = touches.first?.location(in: self) else { return }
        switch stage {
        case .textCanvas:
            if textButtonRect().insetBy(dx: -12, dy: -12).contains(pt) {
                stage = .pureGraphic
                BenchOracle.shared.markVisited("canvas_pure_graphic")
                setNeedsDisplay()
            }
        case .pureGraphic:
            if graphicTargetRect().insetBy(dx: -24, dy: -24).contains(pt) {
                stage = .cleared
                BenchOracle.shared.markVisited("canvas_cleared")
                setNeedsDisplay()
            }
        case .cleared:
            break
        }
    }
}
