import Cocoa

/// A popover for correcting a saved card: the sentence, and where its audio starts and ends.
final class CardEditorViewController: NSViewController {
    private let card: AnkiCard
    private let textField = NSTextField(wrappingLabelWithString: "")
    private let fromLabel = NSTextField(labelWithString: "")
    private let toLabel = NSTextField(labelWithString: "")
    private(set) var clip: (from: Int64, to: Int64)

    var onPlay: ((Int64, Int64) -> Void)?
    var onSave: ((_ text: String, _ from: Int64, _ to: Int64) -> Void)?
    var onRemove: (() -> Void)?
    var onCancel: (() -> Void)?

    init(card: AnkiCard) {
        self.card = card
        clip = card.clip
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var text: String {
        get { textField.stringValue }
        set { textField.stringValue = newValue }
    }

    override func loadView() {
        textField.stringValue = card.text
        textField.isEditable = true
        textField.isSelectable = true
        textField.isBordered = true
        textField.isBezeled = true
        textField.drawsBackground = true
        textField.font = .systemFont(ofSize: 16)

        func button(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.controlSize = .small
            return b
        }
        func row(_ name: String, _ label: NSTextField, _ earlier: Selector, _ later: Selector) -> NSStackView {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            label.widthAnchor.constraint(equalToConstant: 70).isActive = true
            let title = NSTextField(labelWithString: name)
            title.widthAnchor.constraint(equalToConstant: 80).isActive = true
            return NSStackView(views: [title, button("− 0.1 s", earlier), label, button("+ 0.1 s", later)])
        }
        let save = button(card.isInAnki ? "Save to Anki…" : "Save", #selector(savePressed))
        save.keyEquivalent = "\r"
        var actions = [button("▶ Play Clip", #selector(playPressed))]
        if !card.isInAnki { actions.append(button("Remove Card", #selector(removePressed))) }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let cancel = button("Cancel", #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        let bottom = NSStackView(views: actions + [spacer, cancel, save])

        let stack = NSStackView(views: [
            textField, row("Audio starts", fromLabel, #selector(fromEarlier), #selector(fromLater)),
            row("Audio ends", toLabel, #selector(toEarlier), #selector(toLater)), bottom,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        for v in [textField, bottom] as [NSView] {
            v.widthAnchor.constraint(equalToConstant: 360).isActive = true
        }
        let root = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
        ])
        view = root
        showClip()
    }

    private func showClip() {
        func stamp(_ t: Int64) -> String { PlayerViewController.clock(t) + String(format: ".%01d", Int(t % 1000 / 100)) }
        fromLabel.stringValue = stamp(clip.from)
        toLabel.stringValue = stamp(clip.to)
    }

    /// Moves one end of the audio, keeping at least a fifth of a second.
    func nudge(from: Int64 = 0, to: Int64 = 0) {
        clip.from = min(max(0, clip.from + from), clip.to - 200)
        clip.to = max(clip.to + to, clip.from + 200)
        showClip()
    }

    @objc private func fromEarlier() { nudge(from: -100) }
    @objc private func fromLater() { nudge(from: 100) }
    @objc private func toEarlier() { nudge(to: -100) }
    @objc private func toLater() { nudge(to: 100) }
    @objc private func playPressed() { onPlay?(clip.from, clip.to) }
    @objc private func removePressed() { onRemove?() }
    @objc private func cancelPressed() { onCancel?() }

    @objc func savePressed() {
        let corrected = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !corrected.isEmpty { onSave?(corrected, clip.from, clip.to) }
    }
}
