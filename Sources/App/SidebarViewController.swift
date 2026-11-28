import Cocoa

/// The right-hand panel: the dictionary, the words of the subtitles, and their lines.
final class SidebarViewController: NSViewController {
    let dictionary: DictionaryViewController
    let subtitleWords: SubtitleWordsViewController
    let lines: LinesViewController
    let service: DictionaryService
    let known = KnownWords()
    private let tabs = NSSegmentedControl(labels: ["Dictionary", "Words", "Lines"],
                                          trackingMode: .selectOne, target: nil, action: nil)

    init(queue: SubtitleQueue) {
        service = DictionaryService()
        dictionary = DictionaryViewController(service: service)
        subtitleWords = SubtitleWordsViewController(service: service, queue: queue)
        lines = LinesViewController(store: CardStore(service: service))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 600))
        tabs.segmentDistribution = .fillEqually
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.refusesFirstResponder = true
        tabs.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(tabs)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
        ])
        for child in [dictionary, subtitleWords, lines] as [NSViewController] {
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child.view)
            NSLayoutConstraint.activate([
                child.view.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6),
                child.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                child.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                child.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            ])
        }
        view = root
        showDictionary()
    }

    func showDictionary() { show(tab: 0) }
    func showSubtitleWords() { show(tab: 1) }
    func showLines() { show(tab: 2) }

    private func show(tab: Int) {
        tabs.selectedSegment = tab
        dictionary.view.isHidden = tab != 0
        subtitleWords.view.isHidden = tab != 1
        lines.view.isHidden = tab != 2
    }

    @objc private func tabChanged() { show(tab: tabs.selectedSegment) }
}
