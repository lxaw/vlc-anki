import Cocoa

/// Lies over the video while the user draws a box around the burned-in subtitles.
final class SubtitleAreaView: NSView {
    /// The box as fractions of the picture, measured from its top left.
    private(set) var area: CGRect
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?
    let preview = NSTextField(wrappingLabelWithString: "")
    private let videoSize: CGSize
    private var anchor: CGPoint?        // fixed corner while drawing
    private var grab: CGSize?           // offset from the box's corner while moving it

    init(videoSize: CGSize, area: CGRect, button: String) {
        self.videoSize = videoSize
        self.area = area
        super.init(frame: .zero)
        wantsLayer = true

        let help = NSTextField(wrappingLabelWithString:
            "Drag a box around the subtitles, or drag the box to move it. Leave logos outside. "
            + "Play or scrub to a spoken line to check it.")
        help.textColor = .white
        help.font = .systemFont(ofSize: 12)
        preview.textColor = .systemYellow
        preview.font = .systemFont(ofSize: 15, weight: .medium)
        let extract = NSButton(title: button, target: self, action: #selector(confirm))
        extract.bezelStyle = .rounded
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.bezelStyle = .rounded
        for button in [extract, cancel] { button.refusesFirstResponder = true }

        let buttons = NSStackView(views: [extract, cancel])
        let stack = NSStackView(views: [help, preview, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        let bar = Panel()
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 0, alpha: 0.75).cgColor
        bar.layer?.cornerRadius = 8
        for v in [bar, stack] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        bar.addSubview(stack)
        addSubview(bar)
        for label in [help, preview] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: bar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Keeps clicks on the instructions from starting a new box.
    private final class Panel: NSView {
        override func mouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {}
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(pictureRect, cursor: .crosshair) }

    /// Where the picture is drawn: centred and scaled to fit, as VLC does.
    var pictureRect: CGRect { Self.pictureRect(video: videoSize, in: bounds) }

    static func pictureRect(video: CGSize, in bounds: CGRect) -> CGRect {
        let scale = min(bounds.width / video.width, bounds.height / video.height)
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// The box in this view's coordinates.
    var boxRect: CGRect {
        let picture = pictureRect
        return CGRect(x: picture.minX + area.minX * picture.width, y: picture.minY + area.minY * picture.height,
                      width: area.width * picture.width, height: area.height * picture.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shade = NSBezierPath(rect: pictureRect)
        shade.appendRect(boxRect)
        shade.windingRule = .evenOdd
        NSColor(white: 0, alpha: 0.35).setFill()
        shade.fill()
        NSColor.systemYellow.setStroke()
        let outline = NSBezierPath(rect: boxRect)
        outline.lineWidth = 2
        outline.stroke()
    }

    /// A point as fractions of the picture, kept inside it.
    private func fraction(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil), picture = pictureRect
        return CGPoint(x: min(max((p.x - picture.minX) / picture.width, 0), 1),
                       y: min(max((p.y - picture.minY) / picture.height, 0), 1))
    }

    override func mouseDown(with event: NSEvent) {
        let p = fraction(event)
        if area.contains(p) {
            grab = CGSize(width: p.x - area.minX, height: p.y - area.minY)
            anchor = nil
        } else {
            anchor = p
            grab = nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = fraction(event)
        if let grab = grab {
            area.origin = CGPoint(x: min(max(p.x - grab.width, 0), 1 - area.width),
                                  y: min(max(p.y - grab.height, 0), 1 - area.height))
        } else if let anchor = anchor {
            let drawn = CGRect(x: min(anchor.x, p.x), y: min(anchor.y, p.y),
                               width: abs(p.x - anchor.x), height: abs(p.y - anchor.y))
            // Ignore accidental tiny boxes.
            if drawn.width > 0.05 && drawn.height > 0.02 { area = drawn }
        }
        needsDisplay = true
    }

    @objc func confirm() { onConfirm?() }
    @objc private func cancelPressed() { onCancel?() }
}
