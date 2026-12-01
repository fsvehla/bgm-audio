// Small views and helpers shared by the window's parts.

import AppKit
import ImageIO

extension NSFont {
    /// System font with fixed-width digits, so times don't jitter.
    static func digits(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}

@MainActor
func label(_ text: String = "", size: CGFloat = 13, weight: NSFont.Weight = .regular,
    color: NSColor = .labelColor, truncate: NSLineBreakMode = .byTruncatingTail
) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .digits(size, weight: weight)
    field.textColor = color
    field.lineBreakMode = truncate
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
}

/// A horizontal or vertical stack whose spacing and alignment are set in one go.
@MainActor
func stack(_ orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat,
    alignment: NSLayoutConstraint.Attribute, _ views: [NSView]
) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = orientation
    stack.spacing = spacing
    stack.alignment = alignment
    return stack
}

/// A push button that keeps keyboard focus out of the way: the keys belong to playback.
@MainActor
func button(title: String = "", symbol: String? = nil, tooltip: String? = nil, target: AnyObject,
    action: Selector
) -> NSButton {
    let button = NSButton(title: title, target: target, action: action)
    if let symbol {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        button.imagePosition = .imageOnly
    }
    button.bezelStyle = .push
    button.controlSize = .large
    button.toolTip = tooltip
    button.refusesFirstResponder = true
    button.setAccessibilityLabel(tooltip ?? title)
    return button
}

/// A slider that knows while it is being dragged, and shortly after.
final class TrackingSlider: NSSlider {
    private(set) var isDragging = false
    private var lastDrag = Date.distantPast

    /// Don't pull the knob back to the player's position this soon after a drag.
    var isSettled: Bool { !isDragging && Date().timeIntervalSince(lastDrag) > 0.6 }

    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        // Returns when the mouse button is released.
        super.mouseDown(with: event)
        isDragging = false
        lastDrag = Date()
    }
}

/// Chapter marks over the progress slider. Clicks pass through to the slider.
final class MarkerOverlay: NSView {
    /// Chapter starts as fractions of the duration.
    var markers: [Double] = [] {
        didSet { if markers != oldValue { needsDisplay = true } }
    }
    /// The slider's value (0 to 1): no mark is drawn where the knob is.
    var knobPosition = 0.0 {
        didSet { if knobPosition != oldValue { needsDisplay = true } }
    }
    weak var slider: NSSlider?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let cell = slider?.cell as? NSSliderCell, !markers.isEmpty else { return }
        // The knob's centre travels along the bar, less half a knob at each end.
        let bar = cell.barRect(flipped: isFlipped)
        let knob = Self.knobWidth
        let travel = max(0, bounds.width - knob)
        func x(_ fraction: Double) -> CGFloat { knob / 2 + CGFloat(fraction) * travel }
        // Cuts in the bar: the colour of what is behind it.
        NSColor.windowBackgroundColor.setFill()
        for marker in markers where abs(x(marker) - x(knobPosition)) > knob / 2 + 2 {
            NSRect(x: x(marker) - 1, y: bar.midY - 3, width: 2, height: 6).fill()
        }
    }

    /// Width of the slider's knob as it is drawn.
    private static let knobWidth: CGFloat = 20
}

/// Cover art fitted into a box, scaled once to the pixels it covers on screen.
final class ArtworkView: NSView {
    /// Wide enough for a 16:9 video thumbnail, low enough to keep the header short.
    static let box = NSSize(width: 96, height: 64)

    private var data: Data?
    private var imageSize: NSSize?
    private var renderedScale: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.contentsGravity = .resizeAspect
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Cover art")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setArtwork(_ data: Data?) {
        guard data != self.data else { return }
        self.data = data
        imageSize = nil
        if let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
            let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0
        {
            imageSize = NSSize(width: width, height: height)
        }
        renderedScale = 0
        invalidateIntrinsicContentSize()
        render()
    }

    /// Without artwork: a square placeholder.
    override var intrinsicContentSize: NSSize {
        guard let imageSize else { return NSSize(width: Self.box.height, height: Self.box.height) }
        let fit = min(Self.box.width / imageSize.width, Self.box.height / imageSize.height)
        return NSSize(width: (imageSize.width * fit).rounded(), height: (imageSize.height * fit).rounded())
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        render()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderedScale = 0
        render()
    }

    private func render() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard scale != renderedScale else { return }
        renderedScale = scale
        guard let data, imageSize != nil,
            let source = CGImageSourceCreateWithData(data as CFData, nil)
        else {
            layer?.contents = nil
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
            }
            return
        }
        // ImageIO scales down with a high-quality filter; a big cover drawn small
        // by the layer alone would alias.
        let size = intrinsicContentSize
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height) * scale,
        ]
        layer?.backgroundColor = nil
        layer?.contents = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// "Drop an audio file here", shown while nothing is open.
final class PlaceholderView: NSView {
    init(target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        let open = button(title: "Open…", target: target, action: action)
        open.controlSize = .regular
        let content = stack(.vertical, spacing: 12, alignment: .centerX, [
            label("Drop an audio file here", color: .secondaryLabelColor), open,
        ])
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 220),
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        path.lineWidth = 1
        path.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.tertiaryLabelColor.setStroke()
        path.stroke()
    }
}
