import AppKit

@MainActor
final class LoginItemManager {
    static let shared = LoginItemManager()
    private let preferenceKey = "launchAtLogin"
    private let label = "local.promptpocket.login"

    private var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: preferenceKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: preferenceKey)
    }

    func synchronize() {
        if isEnabled {
            installIfNeeded()
        } else {
            try? FileManager.default.removeItem(at: plistURL)
        }
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: preferenceKey)
        if enabled {
            installIfNeeded(force: true)
        } else {
            // 現在のアプリを終了させないよう、登録ファイルだけを削除する。
            // 次回のログインから自動起動されなくなる。
            try? FileManager.default.removeItem(at: plistURL)
        }
    }

    private func installIfNeeded(force: Bool = false) {
        let executable = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/PromptPocket").path
        if !force,
           let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           (plist["ProgramArguments"] as? [String])?.first == executable {
            return
        }

        try? FileManager.default.createDirectory(
            at: plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            "ProcessType": "Interactive"
        ]
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        ) else { return }
        try? data.write(to: plistURL, options: .atomic)

    }
}

struct PromptMemo: Codable, Equatable {
    var id: UUID
    var title: String
    var body: String
    var note: String
    var tags: [String]
}

private struct LegacyPromptMemo: Codable {
    var id: UUID
    var title: String
    var body: String
}

@MainActor
final class PromptStore {
    private(set) var memos: [PromptMemo] = []
    private let legacyFileURL: URL
    private let promptsDirectory: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PromptPocket", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        legacyFileURL = base.appendingPathComponent("prompts.json")
        promptsDirectory = base.appendingPathComponent("Prompts", isDirectory: true)
        try? FileManager.default.createDirectory(at: promptsDirectory, withIntermediateDirectories: true)
        load()
    }

    func add() -> PromptMemo {
        let memo = PromptMemo(id: UUID(), title: "新しいプロンプト", body: "", note: "", tags: [])
        memos.insert(memo, at: 0)
        save()
        return memo
    }

    func update(_ memo: PromptMemo) {
        guard let index = memos.firstIndex(where: { $0.id == memo.id }) else { return }
        memos[index] = memo
        save()
    }

    func delete(id: UUID) {
        memos.removeAll { $0.id == id }
        save()
    }

    private func load() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: promptsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ))?.filter { $0.pathExtension.lowercased() == "md" } ?? []

        memos = urls.compactMap(readMarkdown).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        if !memos.isEmpty { return }

        if let data = try? Data(contentsOf: legacyFileURL),
           let legacy = try? JSONDecoder().decode([LegacyPromptMemo].self, from: data),
           !legacy.isEmpty {
            memos = legacy.map { PromptMemo(id: $0.id, title: $0.title, body: $0.body, note: "", tags: []) }
            save()
            return
        }

        memos = [PromptMemo(
            id: UUID(),
            title: "文章を読みやすくする",
            body: "次の文章を、意味を変えずに読みやすく整えてください。\n\n【文章】\n",
            note: "文章の推敲や、読みづらい下書きを整えるときに使います。",
            tags: ["文章作成", "校正", "ChatGPT"]
        )]
        save()
    }

    private func save() {
        for memo in memos {
            try? markdown(for: memo).write(
                to: promptsDirectory.appendingPathComponent("\(memo.id.uuidString).md"),
                atomically: true,
                encoding: .utf8
            )
        }
        let validNames = Set(memos.map { "\($0.id.uuidString).md" })
        let existing = (try? FileManager.default.contentsOfDirectory(at: promptsDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in existing where url.pathExtension == "md" && !validNames.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func markdown(for memo: PromptMemo) -> String {
        let titleData = try? JSONEncoder().encode(memo.title)
        let encodedTitle = titleData.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        let tagsData = try? JSONEncoder().encode(memo.tags)
        let encodedTags = tagsData.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return """
        ---
        id: \(memo.id.uuidString)
        title: \(encodedTitle)
        tags: \(encodedTags)
        updated: \(ISO8601DateFormatter().string(from: Date()))
        ---

        ## 使い方メモ

        \(memo.note)

        <!-- prompt-pocket:prompt -->
        ## プロンプト

        \(memo.body)
        """
    }

    private func readMarkdown(_ url: URL) -> PromptMemo? {
        guard let text = try? String(contentsOf: url, encoding: .utf8), text.hasPrefix("---\n"),
              let end = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 4)..<text.endIndex) else { return nil }
        let header = String(text[text.index(text.startIndex, offsetBy: 4)..<end.lowerBound])
        var values: [String: String] = [:]
        for line in header.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]).trimmingCharacters(in: .whitespaces) }
        }
        let fallbackID = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
        guard let id = values["id"].flatMap(UUID.init(uuidString:)) ?? fallbackID else { return nil }
        let title = values["title"].flatMap { Data($0.utf8) }.flatMap { try? JSONDecoder().decode(String.self, from: $0) } ?? url.deletingPathExtension().lastPathComponent
        let tags = values["tags"].flatMap { Data($0.utf8) }.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        var content = String(text[end.upperBound...])
        if content.hasPrefix("\n") { content.removeFirst() }
        let marker = "<!-- prompt-pocket:prompt -->"
        let note: String
        let body: String
        if let markerRange = content.range(of: marker) {
            note = cleanSection(String(content[..<markerRange.lowerBound]), heading: "## 使い方メモ")
            body = cleanSection(String(content[markerRange.upperBound...]), heading: "## プロンプト")
        } else {
            note = ""
            body = content
        }
        return PromptMemo(id: id, title: title, body: body, note: note, tags: tags)
    }

    private func cleanSection(_ value: String, heading: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix(heading) {
            result.removeFirst(heading.count)
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }
}

@MainActor
final class PromptPanelController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSTextFieldDelegate, NSTextViewDelegate, NSTokenFieldDelegate {
    private let store: PromptStore
    private let onOpenEditor: (() -> Void)?
    private let showsEditorSettings: Bool
    private var filtered: [PromptMemo] = []
    private var selectedID: UUID?
    private var isLoadingSelection = false
    private var lastSuggestedTags: [String] = []
    private var suggestionMemoID: UUID?

    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private let titleField = NSTextField()
    private let tagsField = NSTokenField()
    private let suggestionsStack = NSStackView()
    private let suggestionsToggleButton = NSButton()
    private let noteView = NSTextView()
    private let bodyView = NSTextView()
    private let statusLabel = NSTextField(labelWithString: "")

    init(store: PromptStore, onOpenEditor: (() -> Void)? = nil, showsEditorSettings: Bool = false) {
        self.store = store
        self.onOpenEditor = onOpenEditor
        self.showsEditorSettings = showsEditorSettings
        super.init(nibName: nil, bundle: nil)
        filtered = store.memos
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 660))
        root.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "プロンプトを検索"
        searchField.delegate = self

        let addButton = NSButton(title: "＋ 新規作成", target: self, action: #selector(addMemo))
        addButton.toolTip = "新しいプロンプトを作成（⌘N）"
        addButton.keyEquivalent = "n"
        addButton.keyEquivalentModifierMask = [.command]
        let editButton = NSButton(title: "編集", target: self, action: #selector(openEditorWindow))
        editButton.toolTip = "消えない編集ウィンドウを開く"
        let deleteButton = NSButton(title: "−", target: self, action: #selector(deleteMemo))
        deleteButton.toolTip = "選択中のプロンプトを削除"

        var toolbarViews: [NSView] = [searchField, addButton]
        if onOpenEditor != nil { toolbarViews.append(editButton) }
        toolbarViews.append(deleteButton)
        let toolbar = NSStackView(views: toolbarViews)
        toolbar.orientation = .horizontal
        toolbar.spacing = 8
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Prompt"))
        column.title = "プロンプト"
        column.width = 220
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.delegate = self
        tableView.dataSource = self
        tableView.target = self
        tableView.doubleAction = #selector(copySelected)
        tableView.usesAlternatingRowBackgroundColors = true

        let listScroll = NSScrollView()
        listScroll.documentView = tableView
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder

        titleField.placeholderString = "タイトル"
        titleField.font = .boldSystemFont(ofSize: 15)
        titleField.delegate = self

        tagsField.placeholderString = "タグを入力（例：議事録, 要約, 仕事）"
        tagsField.delegate = self
        tagsField.tokenizingCharacterSet = CharacterSet(charactersIn: " ,、，\n\t")
        tagsField.completionDelay = 0.15
        tagsField.cell?.usesSingleLineMode = false
        tagsField.cell?.wraps = true
        tagsField.heightAnchor.constraint(equalToConstant: 54).isActive = true
        tagsField.toolTip = "タグ名を入力してスペースを押すとタグになります"

        suggestionsStack.orientation = .vertical
        suggestionsStack.spacing = 4
        suggestionsStack.alignment = .leading
        let recommendButton = NSButton(title: "✨ タグをおすすめ", target: self, action: #selector(recommendTags))
        recommendButton.bezelStyle = .rounded
        recommendButton.toolTip = "タイトル・使い方メモ・プロンプト本文からタグ候補を作ります"
        suggestionsToggleButton.title = "▾"
        suggestionsToggleButton.bezelStyle = .rounded
        suggestionsToggleButton.target = self
        suggestionsToggleButton.action = #selector(toggleSuggestions)
        suggestionsToggleButton.toolTip = "おすすめタグを開閉"
        suggestionsToggleButton.isHidden = true
        suggestionsToggleButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        suggestionsToggleButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let recommendationControls = NSStackView(views: [recommendButton, suggestionsToggleButton])
        recommendationControls.orientation = .horizontal
        recommendationControls.spacing = 5
        recommendationControls.alignment = .centerY
        let suggestionsRow = NSStackView(views: [recommendationControls, suggestionsStack])
        suggestionsRow.orientation = .vertical
        suggestionsRow.spacing = 5
        suggestionsRow.alignment = .leading
        suggestionsRow.widthAnchor.constraint(equalToConstant: 376).isActive = true

        let noteLabel = NSTextField(labelWithString: "使い方・スキルのメモ（コピーされません）")
        noteLabel.font = .boldSystemFont(ofSize: 12)
        noteLabel.textColor = .systemBlue
        noteView.font = .systemFont(ofSize: 13)
        noteView.isRichText = false
        noteView.isAutomaticQuoteSubstitutionEnabled = false
        noteView.isAutomaticDashSubstitutionEnabled = false
        noteView.allowsUndo = true
        noteView.delegate = self
        noteView.textContainerInset = NSSize(width: 8, height: 8)
        noteView.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(calibratedRed: 0.10, green: 0.16, blue: 0.23, alpha: 1)
                : NSColor(calibratedRed: 0.91, green: 0.96, blue: 1.00, alpha: 1)
        }
        let noteScroll = NSScrollView()
        noteScroll.documentView = noteView
        noteScroll.hasVerticalScroller = true
        noteScroll.borderType = .bezelBorder
        noteScroll.heightAnchor.constraint(equalToConstant: 105).isActive = true

        let promptLabel = NSTextField(labelWithString: "コピーするプロンプト本文")
        promptLabel.font = .boldSystemFont(ofSize: 12)
        promptLabel.textColor = .systemGreen
        bodyView.font = .systemFont(ofSize: 14)
        bodyView.isRichText = false
        bodyView.isAutomaticQuoteSubstitutionEnabled = false
        bodyView.isAutomaticDashSubstitutionEnabled = false
        bodyView.allowsUndo = true
        bodyView.delegate = self
        bodyView.textContainerInset = NSSize(width: 8, height: 8)
        bodyView.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(calibratedRed: 0.10, green: 0.21, blue: 0.16, alpha: 1)
                : NSColor(calibratedRed: 0.92, green: 0.99, blue: 0.94, alpha: 1)
        }

        let bodyScroll = NSScrollView()
        bodyScroll.documentView = bodyView
        bodyScroll.hasVerticalScroller = true
        bodyScroll.borderType = .bezelBorder

        let copyButton = NSButton(title: "クリップボードにコピー（⌘C）", target: self, action: #selector(copySelected))
        copyButton.keyEquivalent = "\r"
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right

        let footer = NSStackView(views: [statusLabel, copyButton])
        footer.orientation = .horizontal
        footer.distribution = .fill
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let editor = NSStackView(views: [titleField, tagsField, suggestionsRow, noteLabel, noteScroll, promptLabel, bodyScroll, footer])
        editor.orientation = .vertical
        editor.spacing = 8

        let content = NSStackView(views: [listScroll, editor])
        content.orientation = .horizontal
        content.spacing = 10
        content.distribution = .fill
        listScroll.widthAnchor.constraint(equalToConstant: 230).isActive = true
        editor.widthAnchor.constraint(equalToConstant: 376).isActive = true

        var mainRows: [NSView] = [toolbar]
        if showsEditorSettings {
            let loginToggle = NSButton(
                checkboxWithTitle: "Macへのログイン時にPrompt Pocketを自動起動",
                target: self,
                action: #selector(toggleLaunchAtLogin(_:))
            )
            loginToggle.state = LoginItemManager.shared.isEnabled ? .on : .off
            loginToggle.toolTip = "Macを再起動・再ログインしたときに自動で起動します"
            mainRows.append(loginToggle)
        }
        mainRows.append(content)
        let all = NSStackView(views: mainRows)
        all.orientation = .vertical
        all.spacing = 10
        all.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(all)

        NSLayoutConstraint.activate([
            all.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            all.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            all.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            all.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            content.heightAnchor.constraint(greaterThanOrEqualToConstant: 560),
            bodyScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 210)
        ])

        view = root
        reloadAndSelectFirst()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func reloadFromStore() {
        loadViewIfNeeded()
        let previousID = selectedID
        applyFilter()
        if let previousID,
           let row = filtered.firstIndex(where: { $0.id == previousID }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else {
            reloadAndSelectFirst()
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("PromptCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let value = NSTableCellView()
            value.identifier = id
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            value.addSubview(label)
            value.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: value.leadingAnchor, constant: 7),
                label.trailingAnchor.constraint(equalTo: value.trailingAnchor, constant: -7),
                label.centerYAnchor.constraint(equalTo: value.centerYAnchor)
            ])
            return value
        }()
        cell.textField?.stringValue = filtered[row].title.isEmpty ? "名称未設定" : filtered[row].title
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard tableView.selectedRow >= 0, tableView.selectedRow < filtered.count else {
            selectedID = nil
            showSelection(nil)
            return
        }
        showSelection(filtered[tableView.selectedRow])
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSSearchField === searchField {
            applyFilter()
        } else if obj.object as? NSTextField === titleField || obj.object as? NSTextField === tagsField {
            persistEditor()
        }
    }

    func textDidChange(_ notification: Notification) { persistEditor() }

    func tokenField(_ tokenField: NSTokenField, representedObjectForEditing editingString: String) -> Any? {
        normalizedTag(editingString)
    }

    func tokenField(_ tokenField: NSTokenField, displayStringForRepresentedObject representedObject: Any) -> String? {
        let value = normalizedTag(String(describing: representedObject))
        return value.isEmpty ? nil : "#\(value)"
    }

    func tokenField(
        _ tokenField: NSTokenField,
        completionsForSubstring substring: String,
        indexOfToken tokenIndex: Int,
        indexOfSelectedItem selectedIndex: UnsafeMutablePointer<Int>?
    ) -> [Any]? {
        let query = normalizedTag(substring)
        guard !query.isEmpty else { return nil }
        var seen = Set<String>()
        let matches = store.memos.flatMap(\.tags).filter {
            $0.localizedCaseInsensitiveContains(query) && seen.insert($0).inserted
        }
        selectedIndex?.pointee = matches.isEmpty ? -1 : 0
        return matches
    }

    @objc private func addMemo() {
        let memo = store.add()
        searchField.stringValue = ""
        filtered = store.memos
        tableView.reloadData()
        if let row = filtered.firstIndex(where: { $0.id == memo.id }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            titleField.becomeFirstResponder()
            titleField.currentEditor()?.selectAll(nil)
        }
    }

    @objc private func openEditorWindow() {
        onOpenEditor?()
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSButton) {
        LoginItemManager.shared.setEnabled(sender.state == .on)
    }

    @objc private func deleteMemo() {
        guard let id = selectedID else { return }
        let alert = NSAlert()
        alert.messageText = "このプロンプトを削除しますか？"
        alert.informativeText = "この操作は取り消せません。"
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.delete(id: id)
        applyFilter()
        reloadAndSelectFirst()
    }

    @objc private func copySelected() {
        guard let id = selectedID,
              let memo = store.memos.first(where: { $0.id == id }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(memo.body, forType: .string)
        statusLabel.stringValue = "コピーしました ✓"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            self?.statusLabel.stringValue = ""
        }
    }

    @objc func performCopy(_ sender: Any?) {
        if let textEditor = view.window?.firstResponder as? NSTextView,
           textEditor.selectedRange().length > 0 {
            textEditor.copy(sender)
            statusLabel.stringValue = "選択部分をコピーしました ✓"
            return
        }
        copySelected()
    }

    private func persistEditor() {
        guard !isLoadingSelection, let id = selectedID else { return }
        let updatedMemo = PromptMemo(
            id: id,
            title: titleField.stringValue,
            body: bodyView.string,
            note: noteView.string,
            tags: parsedTags()
        )
        store.update(updatedMemo)

        // 入力中に一覧全体を再読み込みすると、選択変更通知によって
        // エディタの文字列が再設定され、カーソルが末尾へ移動してしまう。
        // 選択状態と編集位置を保つため、変更中の行だけを更新する。
        if let row = filtered.firstIndex(where: { $0.id == id }) {
            filtered[row] = updatedMemo
            tableView.reloadData(
                forRowIndexes: IndexSet(integer: row),
                columnIndexes: IndexSet(integer: 0)
            )
        }
    }

    private func applyFilter(preserveSelection: Bool = false) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filtered = query.isEmpty ? store.memos : store.memos.filter {
            $0.title.localizedCaseInsensitiveContains(query) ||
            $0.body.localizedCaseInsensitiveContains(query) ||
            $0.note.localizedCaseInsensitiveContains(query) ||
            $0.tags.contains { $0.localizedCaseInsensitiveContains(query.replacingOccurrences(of: "#", with: "")) }
        }
        tableView.reloadData()
        if preserveSelection, let id = selectedID, let row = filtered.firstIndex(where: { $0.id == id }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    private func reloadAndSelectFirst() {
        tableView.reloadData()
        if !filtered.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        } else {
            showSelection(nil)
        }
    }

    private func showSelection(_ memo: PromptMemo?) {
        isLoadingSelection = true
        selectedID = memo?.id
        if suggestionMemoID != memo?.id {
            suggestionMemoID = memo?.id
            lastSuggestedTags = []
        }
        titleField.stringValue = memo?.title ?? ""
        tagsField.objectValue = memo?.tags ?? []
        noteView.string = memo?.note ?? ""
        bodyView.string = memo?.body ?? ""
        titleField.isEnabled = memo != nil
        tagsField.isEnabled = memo != nil
        noteView.isEditable = memo != nil
        bodyView.isEditable = memo != nil
        isLoadingSelection = false
        clearSuggestions()
        suggestionsStack.isHidden = false
        suggestionsToggleButton.isHidden = true
        suggestionsToggleButton.title = "▾"
    }

    private func parsedTags() -> [String] {
        let rawValues: [String]
        if let values = tagsField.objectValue as? [String] {
            rawValues = values
        } else if let values = tagsField.objectValue as? [Any] {
            rawValues = values.map { String(describing: $0) }
        } else {
            rawValues = [tagsField.stringValue]
        }
        var seen = Set<String>()
        return rawValues
            .flatMap { $0.components(separatedBy: CharacterSet(charactersIn: ",、，\n\t")) }
            .map(normalizedTag)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func normalizedTag(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "#")))
    }

    private func clearSuggestions() {
        suggestionsStack.arrangedSubviews.forEach {
            suggestionsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
    }

    @objc private func recommendTags() {
        suggestionsStack.isHidden = false
        suggestionsToggleButton.isHidden = false
        suggestionsToggleButton.title = "▾"
        refreshSuggestions()
    }

    @objc private func toggleSuggestions() {
        let shouldHide = !suggestionsStack.isHidden
        suggestionsStack.isHidden = shouldHide
        suggestionsToggleButton.title = shouldHide ? "▸" : "▾"
    }

    private func refreshSuggestions() {
        clearSuggestions()
        guard selectedID != nil else { return }
        let current = Set(parsedTags())
        let excludedRecommendations = Set(["chatgpt", "よく使う", "汎用"])
        let text = (titleField.stringValue + " " + noteView.string + " " + bodyView.string).lowercased()
        let fixedCandidates = ["よく使う汎用", "仕事", "趣味", "生活", "試作", "テンプレート"]
        let fixedRules: [String: String] = [
            "仕事": "仕事 会議 議事録 メール 連絡 業務 顧客 リサーチ 調査",
            "趣味": "趣味 遊び 娯楽 ゲーム 音楽 映画 読書 旅行",
            "生活": "生活 暮らし 家事 料理 健康 買い物 家族",
            "試作": "試作 プロトタイプ 実験 検証 仮案 mvp",
            "テンプレート": "テンプレート 型 雛形 ひな形 定型"
        ]
        let usageCounts = Dictionary(grouping: store.memos.flatMap(\.tags), by: { $0 })
            .mapValues(\.count)

        // 候補名は「固定候補」または「過去に保存されたタグ」だけに限定する。
        // 入力内容は候補の新規生成ではなく、既存候補の順位付けにのみ使う。
        var candidatePool = fixedCandidates
        candidatePool.append(contentsOf: usageCounts.keys.sorted())
        var seenPool = Set<String>()
        var rankedCandidates: [(tag: String, score: Int, order: Int)] = []
        for (index, tag) in candidatePool.enumerated() {
            guard seenPool.insert(tag).inserted,
                  !current.contains(tag),
                  !excludedRecommendations.contains(tag.lowercased()) else { continue }
            var score = min(usageCounts[tag, default: 0] * 5, 40)
            if text.contains(tag.lowercased()) { score += 100 }
            if let keywords = fixedRules[tag],
               keywords.split(separator: " ").contains(where: { text.contains($0) }) {
                score += 70
            }
            if tag == "よく使う汎用" { score += 4 }
            rankedCandidates.append((tag: tag, score: score, order: index))
        }
        let ranked = rankedCandidates.sorted {
            $0.score == $1.score ? $0.order < $1.order : $0.score > $1.score
        }

        // 直前に表示した候補を避ける。関連候補が4件に満たない場合は、
        // 固定候補・過去タグの残りからランダムに補う。
        let previous = Set(lastSuggestedTags)
        let available = ranked.filter { !previous.contains($0.tag) }
        var chosen = Array(available.filter { $0.score > 0 }.prefix(4))
        if chosen.count < 4 {
            let chosenNames = Set(chosen.map(\.tag))
            let fallback = available.filter { $0.score == 0 && !chosenNames.contains($0.tag) }.shuffled()
            chosen.append(contentsOf: fallback.prefix(4 - chosen.count))
        }
        lastSuggestedTags = chosen.map(\.tag)

        if lastSuggestedTags.isEmpty {
            let emptyLabel = NSTextField(labelWithString: "ほかに未表示のタグはありません")
            emptyLabel.textColor = .secondaryLabelColor
            suggestionsStack.addArrangedSubview(emptyLabel)
            return
        }

        var suggestionButtons: [NSButton] = []
        for tag in lastSuggestedTags {
            let button = NSButton(title: "+ #\(tag)", target: self, action: #selector(addSuggestedTag(_:)))
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.identifier = NSUserInterfaceItemIdentifier(tag)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 112).isActive = true
            suggestionButtons.append(button)
            if suggestionButtons.count == 4 { break }
        }
        for start in stride(from: 0, to: suggestionButtons.count, by: 2) {
            let end = min(start + 2, suggestionButtons.count)
            let row = NSStackView(views: Array(suggestionButtons[start..<end]))
            row.orientation = .horizontal
            row.spacing = 6
            row.alignment = .centerY
            suggestionsStack.addArrangedSubview(row)
        }
    }

    @objc private func addSuggestedTag(_ sender: NSButton) {
        guard let tag = sender.identifier?.rawValue else { return }
        var tags = parsedTags()
        guard !tags.contains(tag) else { return }
        tags.append(tag)
        tagsField.objectValue = tags
        persistEditor()
        sender.isEnabled = false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let store = PromptStore()
    private var editorWindowController: NSWindowController?
    private var eventMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        LoginItemManager.shared.synchronize()
        installEditMenu()
        installControlUndoShortcut()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "Prompt Pocket")
            button.toolTip = "Prompt Pocket"
            button.action = #selector(togglePopover)
            button.target = self
        }

        popover.contentSize = NSSize(width: 640, height: 660)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = makePopoverController()
    }

    private func installEditMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Prompt Pocketを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "編集")
        editMenu.addItem(withTitle: "取り消す", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "やり直す", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "切り取り", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "コピー", action: #selector(PromptPanelController.performCopy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "貼り付け", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "すべて選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        NSApp.mainMenu = mainMenu
    }

    private func installControlUndoShortcut() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags.contains(.control),
                  event.charactersIgnoringModifiers?.lowercased() == "z",
                  let undoManager = NSApp.keyWindow?.firstResponder?.undoManager else {
                return event
            }
            if flags.contains(.shift) {
                if undoManager.canRedo { undoManager.redo() }
            } else if undoManager.canUndo {
                undoManager.undo()
            }
            return nil
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // 編集ウィンドウ側で追加した内容を反映するため、開くたびに一覧を作り直す。
            popover.contentViewController = makePopoverController()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func makePopoverController() -> PromptPanelController {
        PromptPanelController(store: store) { [weak self] in
            self?.showEditorWindow()
        }
    }

    private func showEditorWindow() {
        if editorWindowController == nil {
            let controller = PromptPanelController(store: store, showsEditorSettings: true)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 700),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Prompt Pocket — プロンプトを編集"
            window.contentViewController = controller
            window.minSize = NSSize(width: 640, height: 680)
            window.isReleasedWhenClosed = false
            window.center()
            editorWindowController = NSWindowController(window: window)
        }
        popover.performClose(nil)
        (editorWindowController?.window?.contentViewController as? PromptPanelController)?.reloadFromStore()
        editorWindowController?.showWindow(nil)
        editorWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
