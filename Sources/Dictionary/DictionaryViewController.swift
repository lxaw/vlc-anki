import Cocoa

/// The dictionary tab: a search field above the matching definitions.
final class DictionaryViewController: NSViewController, NSSearchFieldDelegate, NSTextViewDelegate {
    private let service: DictionaryService
    private let searchField = NSSearchField()
    private var backButton: NSButton!
    private let modeControl = NSSegmentedControl(labels: ["Auto", "Pinyin", "English"],
                                                 trackingMode: .selectOne, target: nil, action: nil)
    private let languageControl = NSSegmentedControl(labels: ["English", "中文"],
                                                     trackingMode: .selectOne, target: nil, action: nil)
    private let scrollView = NSTextView.scrollableTextView()
    private var textView: NSTextView { scrollView.documentView as! NSTextView }
    private let credit = NSTextField(wrappingLabelWithString: "")

    private var pending: DispatchWorkItem?
    private var generation = 0
    private var history: [String] = []

    /// Called when the user presses Escape in an empty search field.
    var onLeaveSearch: (() -> Void)?

    /// The text currently shown below the search field.
    var resultText: String { textView.string }

    init(service: DictionaryService) {
        self.service = service
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 600))

        backButton = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!,
                              target: self, action: #selector(goBack))
        backButton.isBordered = false
        backButton.isEnabled = false
        backButton.toolTip = "Previous word"
        backButton.refusesFirstResponder = true

        searchField.placeholderString = "汉字, pinyin, or English"
        searchField.font = .systemFont(ofSize: 15)
        searchField.controlSize = .large
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchNow)
        searchField.sendsWholeSearchString = true

        modeControl.selectedSegment = 0
        modeControl.segmentDistribution = .fillEqually
        modeControl.target = self
        modeControl.action = #selector(searchNow)
        modeControl.toolTip = "How to read what you type"
        modeControl.refusesFirstResponder = true

        let languageLabel = NSTextField(labelWithString: "Definitions in")
        languageLabel.font = .systemFont(ofSize: 11)
        languageLabel.textColor = .secondaryLabelColor
        languageControl.segmentDistribution = .fillEqually
        languageControl.controlSize = .small
        languageControl.target = self
        languageControl.action = #selector(languageChanged)
        languageControl.refusesFirstResponder = true

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.delegate = self
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true

        credit.font = .systemFont(ofSize: 10)
        credit.textColor = .tertiaryLabelColor
        credit.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for v in [backButton, searchField, modeControl, languageLabel, languageControl, scrollView, credit] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            backButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 20),
            searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            searchField.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 4),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            modeControl.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            modeControl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            modeControl.trailingAnchor.constraint(equalTo: searchField.trailingAnchor),
            languageControl.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 8),
            languageControl.trailingAnchor.constraint(equalTo: searchField.trailingAnchor),
            languageControl.widthAnchor.constraint(equalToConstant: 140),
            languageLabel.leadingAnchor.constraint(equalTo: modeControl.leadingAnchor),
            languageLabel.centerYAnchor.constraint(equalTo: languageControl.centerYAnchor),
            scrollView.topAnchor.constraint(equalTo: languageControl.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: credit.topAnchor, constant: -4),
            credit.leadingAnchor.constraint(equalTo: modeControl.leadingAnchor),
            credit.trailingAnchor.constraint(equalTo: searchField.trailingAnchor),
            credit.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(preferencesChanged),
                                               name: Preferences.changed, object: nil)
        showMessage("Loading dictionary…")
        preferencesChanged()
    }

    func focusSearch() {
        view.window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    /// Looks up a word chosen by clicking, remembering the previous search for the back button.
    func search(for text: String) {
        let current = searchField.stringValue
        if !current.isEmpty && current != text {
            history.append(current)
            backButton.isEnabled = true
        }
        searchField.stringValue = text
        searchNow()
    }

    @objc private func goBack() {
        guard let previous = history.popLast() else { return }
        backButton.isEnabled = !history.isEmpty
        searchField.stringValue = previous
        searchNow()
    }

    @objc private func languageChanged() {
        Preferences.chineseDefinitions = languageControl.selectedSegment == 1
    }

    @objc private func preferencesChanged() {
        languageControl.selectedSegment = Preferences.chineseDefinitions ? 1 : 0
        credit.stringValue = Preferences.chineseDefinitions
            ? "两岸词典 © 中华文化总会 (CC BY-NC-ND 4.0) · 重编国语辞典修订本 © 台湾教育部 (CC BY-ND 3.0 TW) · CC-CEDICT"
            : "Dictionary: CC-CEDICT (CC BY-SA 4.0)"
        searchNow()
    }

    // MARK: - Searching

    func controlTextDidChange(_ notification: Notification) {
        // Wait while an input method (e.g. Pinyin) is still composing characters.
        if (searchField.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.searchNow() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) && textView.string.isEmpty {
            onLeaveSearch?()
            return true
        }
        return false
    }

    @objc private func searchNow() {
        pending?.cancel()
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = SearchMode(rawValue: modeControl.selectedSegment) ?? .auto
        let chinese = Preferences.chineseDefinitions, traditional = Preferences.traditionalCharacters
        generation += 1
        let current = generation

        // An empty result means there is nothing to search for; nil means no matches.
        service.perform({ [service] dictionary -> NSAttributedString? in
            if query.isEmpty { return NSAttributedString() }
            let sections = dictionary.search(query, mode: mode)
            if !chinese { return sections.isEmpty ? nil : EntryFormatter.format(sections) }
            let text = EntryFormatter.formatChinese(sections,
                query: query.trimmingCharacters(in: .punctuationCharacters),
                definitions: try service.chineseDefinitions(), dictionary: dictionary, traditional: traditional)
            return text.length == 0 ? nil : text
        }, completion: { [weak self] result in
            guard let self = self, current == self.generation else { return }
            switch result {
            case .success(let text?) where text.length > 0:
                self.show(text)
            case .success(.some):
                self.showMessage("Type or paste a word or a whole sentence.\n\n你好 · nihao · ni3 hao3 · hello")
            case .success(.none):
                self.showMessage("No matches for “\(query)”.")
            case .failure(let error):
                self.showMessage("The dictionary could not be loaded.\n\(error.localizedDescription)")
            }
        })
    }

    // MARK: - Display

    private func show(_ text: NSAttributedString) {
        textView.textStorage?.setAttributedString(text)
        textView.scroll(.zero)
    }

    private func showMessage(_ message: String) {
        show(NSAttributedString(string: message, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
    }

    /// Chinese words inside results are links that look them up.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let word = link as? String else { return false }
        search(for: word)
        return true
    }
}
