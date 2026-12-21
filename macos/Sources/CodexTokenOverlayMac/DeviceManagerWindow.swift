import AppKit
import CodexTokenCore

/// "내 기기 관리" (Windows DeviceManagerForm, 720 × 380): which devices in the share folder are the user's own. Devices
/// join by themselves; here they can be named, left out (check box), merged (same computer, new ID), given to another
/// person sharing the folder, or taken off the list, and the share folder can be picked by hand.
final class DeviceManagerWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let link: DriveShareLink
    private let setFolder: (String?) -> Void
    private let status = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()
    private let hint = NSTextField(wrappingLabelWithString:
        "체크 = 셈에 넣음. 주인이 같은 기기끼리 '나', 주인이 다른 기기는 그 사람으로 셈.\n합치기: 같은 컴퓨터가 Windows·macOS 재설치 등으로 두 번 보일 때 두 줄을 골라 누름.")
    private lazy var renameButton = button("이름 바꾸기", #selector(rename))
    private lazy var ownerButton = button("주인 정하기…", #selector(setOwner))
    private lazy var defaultOwnerButton = button("기본 주인 이름…", #selector(setDefaultOwner))
    private lazy var mergeButton = button("합치기", #selector(mergeOrSplit))
    private lazy var removeButton = button("목록에서 지우기", #selector(remove))
    private lazy var folderButton = button("공유 폴더 바꾸기…", #selector(pickFolder))
    private lazy var automaticButton = button("자동(구글 드라이브)으로", #selector(automatic))
    private lazy var closeButton = button("닫기", #selector(closeWindow))
    private var rows: [DeviceRow] = []
    /// "Now" for the last-seen column (fixed in drafts).
    var now: () -> Date = Date.init
    /// The share folder as the status line shows it (the home folder as ~).
    var folderText: (URL) -> String = { ($0.path as NSString).abbreviatingWithTildeInPath }
    static let columns: [(id: String, title: String, width: CGFloat)] = [
        ("check", "", 24), ("name", "이름", 140), ("owner", "주인", 100), ("state", "상태", 170), ("seen", "마지막으로 보임", 110), ("id", "기기 ID", 110)]

    init(link: DriveShareLink, setFolder: @escaping (String?) -> Void) {
        self.link = link
        self.setFolder = setFolder
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 380), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "내 기기 관리"
        window.minSize = NSSize(width: 520, height: 300)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        build()
        fill()
    }

    required init?(coder: NSCoder) { nil }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func build() {
        guard let content = window?.contentView else { return }
        for (id, title, width) in Self.columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            if id == "check" { column.minWidth = width; column.maxWidth = width }
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .plain
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 20
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(rename)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        status.font = .systemFont(ofSize: NSFont.systemFontSize)
        status.maximumNumberOfLines = 3
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let deviceButtons = NSStackView(views: [renameButton, ownerButton, defaultOwnerButton, mergeButton, removeButton])
        deviceButtons.orientation = .horizontal
        deviceButtons.spacing = 6
        deviceButtons.alignment = .centerY
        deviceButtons.distribution = .fill
        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footerSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let footerButtons = NSStackView(views: [folderButton, automaticButton, footerSpacer, closeButton])
        footerButtons.orientation = .horizontal
        footerButtons.spacing = 6
        footerButtons.alignment = .centerY
        footerButtons.distribution = .fill
        let buttons = NSStackView(views: [deviceButtons, footerButtons])
        buttons.orientation = .vertical
        buttons.spacing = 6
        buttons.alignment = .leading
        buttons.distribution = .fill
        closeButton.keyEquivalent = "\u{1b}"
        for view in [status, scroll, hint, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            status.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            hint.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            buttons.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 8),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
            deviceButtons.trailingAnchor.constraint(lessThanOrEqualTo: buttons.trailingAnchor),
            footerButtons.widthAnchor.constraint(equalTo: buttons.widthAnchor),
        ])
    }

    private var share: DriveShare? { link.share() }

    /// Shown again (also when it was left behind other windows) and read anew.
    func reveal() {
        fill()
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func fill() {
        let share = self.share
        status.stringValue = (share?.status ?? link.status) + "\n공유 폴더: "
            + (share.map { folderText($0.baseFolder) } ?? link.folderOverride ?? "구글 드라이브를 찾는 중") + (link.folderOverride == nil ? " (자동)" : " (직접 지정)")
        let selected = Set(table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].id : nil })
        rows = share?.listDevices() ?? []
        table.reloadData()
        table.selectRowIndexes(IndexSet(rows.indices.filter { selected.contains(rows[$0].id) }), byExtendingSelection: false)
        automaticButton.isHidden = link.folderOverride == nil
        defaultOwnerButton.isHidden = !(rows.contains { !$0.mine } || share?.defaultOwner != nil)
        updateButtons()
    }

    private var selectedRows: [DeviceRow] { table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil } }

    private func updateButtons() {
        let selected = selectedRows, connected = share != nil
        renameButton.isEnabled = connected && selected.count == 1
        ownerButton.isEnabled = connected && !selected.isEmpty
        mergeButton.title = selected.count == 1 && selected[0].mergedInto != nil ? "합치기 풀기" : "합치기"
        mergeButton.isEnabled = connected && (selected.count == 2 || (selected.count == 1 && selected[0].mergedInto != nil))
        removeButton.isEnabled = connected && !selected.isEmpty && selected.allSatisfy { !$0.isThis }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    /// The row's text in a column ("이 기기", "셈에서 뺌", "다른 사람", "<name>에 합쳐짐"; "방금", "기록 없음").
    func text(_ row: DeviceRow, _ column: String) -> String {
        switch column {
        case "name": return row.name
        case "owner": return row.owner
        case "state":
            if let into = row.mergedInto { return "\(rows.first { $0.id.lowercased() == into.lowercased() }?.name ?? into)에 합쳐짐" }
            return row.isThis ? "이 기기" : row.excluded ? "셈에서 뺌" : row.mine ? "" : "다른 사람"
        case "seen": return row.lastSeen.map { DriveShare.ago(now().timeIntervalSince($0)) } ?? "기록 없음"
        case "id": return row.id
        default: return ""
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard let column = tableColumn?.identifier.rawValue, index < rows.count else { return nil }
        let row = rows[index]
        if column == "check" {
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(checked(_:)))
            box.state = row.excluded ? .off : .on
            box.tag = index
            box.isEnabled = !row.isThis
            return box
        }
        let label = NSTextField(labelWithString: text(row, column))
        label.lineBreakMode = .byTruncatingTail
        label.textColor = row.excluded || row.mergedInto != nil ? .secondaryLabelColor : .labelColor
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    // MARK: actions

    @objc private func checked(_ sender: NSButton) {
        guard let share, sender.tag < rows.count, !rows[sender.tag].isThis else { fill(); return }
        share.setExcluded(rows[sender.tag].id, sender.state == .off)
        fill()
    }

    @objc private func rename() {
        guard let share, selectedRows.count == 1, let row = selectedRows.first,
              let name = Self.prompt("이름 바꾸기", "이 기기를 부를 이름 (비우면 컴퓨터 이름):", row.name) else { return }
        share.rename(row.id, name)
        fill()
    }

    /// Whose the selected devices are; the first time someone else is named, the default owner is asked for too.
    @objc private func setOwner() {
        let selected = selectedRows
        guard let share, !selected.isEmpty else { return }
        let current = selected.count == 1 && selected[0].owner.lowercased() != (share.defaultOwner ?? DriveShare.defaultOwnerName).lowercased()
            ? selected[0].owner : ""
        guard let name = Self.prompt("주인 정하기", "이 기기를 쓰는 사람 (비우면 기본 주인):", current) else { return }
        for row in selected { share.setOwner(row.id, name) }
        if !name.trimmingCharacters(in: .whitespaces).isEmpty && share.defaultOwner == nil { setDefaultOwner() }
        fill()
    }

    @objc private func setDefaultOwner() {
        guard let share, let name = Self.prompt("기본 주인 이름", "주인을 따로 정하지 않은 기기의 주인 (다른 사람 화면에 이 이름으로 보임):",
                                                share.defaultOwner ?? "") else { return }
        share.setDefaultOwner(name)
        fill()
    }

    @objc private func mergeOrSplit() {
        guard let share else { return }
        let selected = selectedRows
        if selected.count == 1, selected[0].mergedInto != nil {
            share.unmerge(selected[0].id)
        } else if selected.count == 2 {
            // The one seen most recently stays; the older one is folded into it.
            let ordered = selected.sorted { a, b in a.isThis != b.isThis ? a.isThis : (a.lastSeen ?? .distantPast) > (b.lastSeen ?? .distantPast) }
            let (keep, fold) = (ordered[0], ordered[1])
            guard Self.confirm("합치기", "'\(fold.name)'을(를) '\(keep.name)'에 합칠까요?\n같은 컴퓨터일 때만 합치면 됨.") else { return }
            share.merge(fold.id, into: keep.id)
        }
        fill()
    }

    @objc private func remove() {
        let selected = selectedRows
        guard let share, !selected.isEmpty, !selected.contains(where: \.isThis),
              Self.confirm("목록에서 지우기", "\(selected.map(\.name).joined(separator: ", "))을(를) 목록에서 지울까요?\n그 기기의 공유 파일도 지움. 아직 쓰는 기기면 다시 나타남.")
        else { return }
        for row in selected { share.remove(row.id) }
        fill()
    }

    @objc private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "같이 볼 수 있는 폴더 (예: 두 구글 계정이 함께 쓰는 공유 폴더, 또는 공유받은 TokenOverlay 폴더)"
        if let base = share?.baseFolder { panel.directoryURL = base.deletingLastPathComponent() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setFolder(url.path)
        fill()
    }

    @objc private func automatic() { setFolder(nil); fill() }

    @objc private func closeWindow() { window?.close() }

    // MARK: questions

    /// A one-line text question; nil when cancelled.
    static func prompt(_ title: String, _ question: String, _ initial: String) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = question
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: "확인")
        alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    static func confirm(_ title: String, _ question: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = question
        alert.addButton(withTitle: "확인")
        alert.addButton(withTitle: "취소")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
