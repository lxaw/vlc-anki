import Cocoa

/// The strip above the video: the background sound and its volume, and how long to watch, how
/// long to rest and how many times. On one line when it fits, otherwise on two.
final class FocusBar: NSView {
    private static let shownKey = "focusBarShown"
    /// The space between the two groups of controls when they share a line.
    private static let rowGap: CGFloat = 18

    /// Whether the user wants the strip; it is there to begin with.
    static var chosen: Bool {
        get { UserDefaults.standard.object(forKey: shownKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: shownKey) }
    }

    private let focus: FocusController
    private let soundPopup = NSPopUpButton()
    private let volume = NSSlider(value: 0.35, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let watch = NumberField(Timebox.Plan.watchMinutes)
    private let rest = NumberField(Timebox.Plan.restSeconds)
    private let rounds = NumberField(Timebox.Plan.roundCount)
    private let startButton = NSButton(title: "Start", target: nil, action: nil)
    private let pauseButton = NSButton(title: "Pause", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let setup = NSStackView()
    private let soundRow = NSStackView()
    private let timerRow = NSStackView()
    private let content = NSStackView()

    var onChooseAudio: (() -> Void)?
    var onHide: (() -> Void)?
    /// Gives the keyboard back to the video.
    var onDone: (() -> Void)?

    init(focus: FocusController) {
        self.focus = focus
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.15, alpha: 1).cgColor
        build()
        let plan = Timebox.Plan.saved()
        watch.value = Int(plan.watch / 60)
        rest.value = Int(plan.rest)
        rounds.value = plan.rounds
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        func label(_ text: String) -> NSTextField {
            let l = NSTextField(labelWithString: text)
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            return l
        }
        func icon(_ name: String, _ description: String) -> NSImageView {
            let view = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: description) ?? NSImage())
            view.contentTintColor = .secondaryLabelColor
            view.toolTip = description
            return view
        }

        soundPopup.addItems(withTitles: ["Sound off"] + BackgroundSound.Kind.allCases.map(\.title))
        soundPopup.menu?.addItem(.separator())
        soundPopup.addItem(withTitle: "Choose Audio…")
        soundPopup.toolTip = "Background sound (B turns it on and off)"
        soundPopup.target = self
        soundPopup.action = #selector(soundChosen)
        volume.target = self
        volume.action = #selector(volumeChanged)
        volume.toolTip = "Volume of the background sound"
        volume.setAccessibilityLabel("Background sound volume")
        volume.widthAnchor.constraint(equalToConstant: 100).isActive = true

        watch.toolTip = "Minutes of watching in each round"
        rest.toolTip = "Seconds of rest between rounds"
        rounds.toolTip = "How many times to repeat"
        for field in [watch, rest, rounds] {
            field.onChange = { [weak self] in self?.savePlan() }
            field.onReturn = { [weak self] in self?.onDone?() }
        }
        func group(_ name: String, _ field: NumberField, _ unit: String) -> NSStackView {
            let stack = NSStackView(views: [label(name), field, label(unit)])
            stack.spacing = 3
            return stack
        }
        setup.setViews([group("Watch", watch, "min"), group("Rest", rest, "s"), group("Repeat", rounds, "×")],
                       in: .leading)
        setup.spacing = 10

        status.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        status.textColor = .controlAccentColor
        startButton.target = self
        startButton.action = #selector(startOrEnd)
        pauseButton.target = self
        pauseButton.action = #selector(pauseTimer)

        for control in [soundPopup, volume, startButton, pauseButton] as [NSControl] {
            control.controlSize = .small
            control.font = .systemFont(ofSize: 11)
            control.refusesFirstResponder = true
        }

        soundRow.setViews([icon("headphones", "Background sound"), soundPopup, icon("speaker.fill", "Volume"),
                           volume], in: .leading)
        soundRow.spacing = 6
        timerRow.setViews([setup, status, startButton, pauseButton], in: .leading)
        timerRow.spacing = 10
        content.setViews([soundRow, timerRow], in: .leading)
        content.spacing = Self.rowGap
        // The strip must not hold the window wide: it changes to two lines instead.
        content.setClippingResistancePriority(.defaultLow, for: .horizontal)

        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Hide") ?? NSImage(),
                             target: self, action: #selector(hidePressed))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = "Hide this strip (T shows it again)"
        close.refusesFirstResponder = true

        for view in [content, close] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            content.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -6),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            close.topAnchor.constraint(equalTo: topAnchor, constant: 9),
        ])
    }

    /// Whether the controls are on two lines.
    var isWrapped: Bool { content.orientation == .vertical }

    override func layout() {
        let rows = [soundRow, timerRow].map { $0.fittingSize.width }
        // Not content.spacing, which changes with the answer: near the limit the strip would then
        // switch between one line and two until AppKit gave up and ended the app.
        let wrap = bounds.width < rows.reduce(0, +) + Self.rowGap + 44
        if wrap != isWrapped {
            content.orientation = wrap ? .vertical : .horizontal
            content.alignment = wrap ? .leading : .centerY
            content.spacing = wrap ? 6 : Self.rowGap
        }
        super.layout()
    }

    /// Brings the controls up to date with the sound and the session.
    func refresh() {
        let sound = focus.sound
        let index = sound.isOn ? 1 + (BackgroundSound.Kind.allCases.firstIndex(of: sound.kind) ?? 0) : 0
        if soundPopup.indexOfSelectedItem != index { soundPopup.selectItem(at: index) }
        volume.floatValue = sound.volume
        let files = sound.files
        soundPopup.item(withTitle: BackgroundSound.Kind.ownAudio.title)?.toolTip = files.isEmpty ? "No audio chosen yet"
            : files[0].lastPathComponent + (files.count > 1 ? " and \(files.count - 1) more" : "")
        let box = focus.timebox
        setup.isHidden = box != nil
        status.isHidden = box == nil
        pauseButton.isHidden = box == nil
        status.stringValue = focus.status ?? ""
        let start = box == nil ? "Start" : "End"
        if startButton.title != start { startButton.title = start }
        let pause = box?.isPaused == true ? "Resume" : "Pause"
        if pauseButton.title != pause { pauseButton.title = pause }
        startButton.toolTip = box == nil ? "Start timed watching. The timer runs even while the video is paused."
                                         : "End the session"
        needsLayout = true
    }

    private func savePlan() {
        Timebox.Plan(watch: Double(watch.value) * 60, rest: Double(rest.value), rounds: rounds.value).save()
    }

    @objc private func soundChosen() {
        let index = soundPopup.indexOfSelectedItem
        let kinds = BackgroundSound.Kind.allCases
        if index == 0 { return focus.sound.stop() }
        guard index <= kinds.count, !(kinds[index - 1] == .ownAudio && focus.sound.files.isEmpty) else {
            refresh()
            onChooseAudio?()
            return
        }
        focus.sound.play(kinds[index - 1])
    }

    @objc private func volumeChanged() { focus.sound.volume = volume.floatValue }
    @objc private func pauseTimer() { focus.togglePause() }
    @objc private func hidePressed() { onHide?() }

    @objc private func startOrEnd() {
        if focus.isRunning { return focus.end() }
        // Takes in a number still being typed.
        onDone?()
        savePlan()
        focus.start()
    }
}

/// A small whole number within limits, typed or stepped.
final class NumberField: NSStackView, NSTextFieldDelegate {
    private let field = NSTextField()
    private let stepper = NSStepper()
    private let range: ClosedRange<Int>
    var onChange: (() -> Void)?
    var onReturn: (() -> Void)?

    var value: Int {
        get { stepper.integerValue }
        set {
            stepper.integerValue = min(max(newValue, range.lowerBound), range.upperBound)
            field.integerValue = stepper.integerValue
        }
    }

    init(_ range: ClosedRange<Int>) {
        self.range = range
        super.init(frame: .zero)
        stepper.minValue = Double(range.lowerBound)
        stepper.maxValue = Double(range.upperBound)
        stepper.valueWraps = false
        stepper.controlSize = .small
        stepper.refusesFirstResponder = true
        stepper.target = self
        stepper.action = #selector(stepped)
        field.alignment = .right
        field.controlSize = .small
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 36).isActive = true
        spacing = 2
        addArrangedSubview(field)
        addArrangedSubview(stepper)
        value = range.lowerBound
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var toolTip: String? { didSet { field.toolTip = toolTip; stepper.toolTip = toolTip } }

    @objc private func stepped() {
        field.integerValue = stepper.integerValue
        onChange?()
    }

    func controlTextDidChange(_ notification: Notification) {
        // The stepper follows the typing; the field is tidied once editing ends.
        if let typed = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) {
            stepper.integerValue = min(max(typed, range.lowerBound), range.upperBound)
            onChange?()
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        field.integerValue = stepper.integerValue
        onChange?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:))
                || command == #selector(NSResponder.cancelOperation(_:)) else { return false }
        field.integerValue = stepper.integerValue
        onReturn?()
        return true
    }
}
