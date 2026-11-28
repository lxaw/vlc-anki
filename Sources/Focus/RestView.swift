import Cocoa

/// Covers the player during a rest, and when a session is done.
final class RestView: NSView {
    private let title = NSTextField(labelWithString: "")
    private let countdown = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let main = NSButton(title: "", target: nil, action: nil)
    private let end = NSButton(title: "End Session", target: nil, action: nil)
    var onMain: (() -> Void)?
    var onEnd: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.04, alpha: 0.96).cgColor

        title.font = .systemFont(ofSize: 26, weight: .semibold)
        countdown.font = .monospacedDigitSystemFont(ofSize: 64, weight: .light)
        detail.font = .systemFont(ofSize: 14)
        detail.textColor = NSColor(white: 1, alpha: 0.65)
        detail.alignment = .center
        detail.isSelectable = false
        for label in [title, countdown] { label.textColor = .white }
        for (button, action) in [(main, #selector(mainPressed)), (end, #selector(endPressed))] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
            button.refusesFirstResponder = true
        }

        let buttons = NSStackView(views: [main, end])
        buttons.spacing = 12
        let stack = NSStackView(views: [title, countdown, detail, buttons])
        stack.orientation = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for label in [title, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// A nil `time` means the session is done: no countdown, and only the main button.
    func show(title: String, time: String?, detail: String, button: String) {
        self.title.stringValue = title
        countdown.stringValue = time ?? ""
        countdown.isHidden = time == nil
        self.detail.stringValue = detail
        main.title = button
        end.isHidden = time == nil
    }

    // Clicks stop here rather than reaching the video and its controls.
    override func mouseDown(with event: NSEvent) {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func mainPressed() { onMain?() }
    @objc private func endPressed() { onEnd?() }
}
