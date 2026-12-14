import AppKit
import SwiftUI

struct TodoView: View {
    @ObservedObject var store: TodoStore
    @ObservedObject var updater: Updater
    @State private var draft = ""
    @State private var dragY: CGFloat = 0
    @State private var grabOffset: CGFloat = 0
    @State private var rowHeights: [ListRow.ID: CGFloat] = [:]
    /// Where the cursor is during a drag, measured from the top of the visible part of the list.
    @State private var pointerY: CGFloat = 0
    @State private var autoScroll = AutoScroller()
    /// True while the mouse is held on a row. SwiftUI resets it when a drag ends or is cancelled
    /// (a cancelled drag skips onEnded), so it's what ends the drag.
    @GestureState private var reorderActive = false
    @State private var listGeneration = 0
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Add a task…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($inputFocused)
                .onSubmit {
                    store.add(draft)
                    draft = ""
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            if store.items.isEmpty {
                Text("Nothing to do.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(store.rows) { row in
                            Group {
                                switch row {
                                case .item(let item): itemRow(item)
                                case .header(let section): SectionHeader(section: section, store: store)
                                }
                            }
                            .background(GeometryReader { g in
                                Color.clear.preference(key: RowHeightsKey.self, value: [row.id: g.size.height])
                            })
                            .zIndex(row.id == draggedRow ? 1 : 0)
                        }
                    }
                    .id(listGeneration)
                    .coordinateSpace(name: "list")
                    .onPreferenceChange(RowHeightsKey.self) { rowHeights = $0 }
                    .padding(.vertical, listPadding)
                    .background(EnclosingScrollView { autoScroll.scrollView = $0 })
                }
                .coordinateSpace(name: "viewport")
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: reorderActive) { _, active in
                    if !active { endDrag() }
                }
            }

            if let update = updater.available {
                Divider()
                Link("Update available: version \(update.version)", destination: update.url)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
            }
        }
        .frame(width: 280)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        .onAppear { inputFocused = true }
    }
}

extension TodoView {
    private var listPadding: CGFloat { 4 }

    private var draggedRow: ListRow.ID? { store.draggingID.map(ListRow.ID.item) }

    private func itemRow(_ item: TodoItem) -> some View {
        let isGoal = item.id == store.goalID
        let isDragging = store.draggingID == item.id
        return TodoRow(item: item, isGoal: isGoal, store: store)
            .background(isDragging ? Color.white : Color.clear)
            .shadow(color: .black.opacity(isDragging ? 0.12 : 0), radius: 4, y: 1)
            .offset(y: isDragging ? draggedRowTop(item.id) - layoutMinY(.item(item.id)) : 0)
            // The dragged row tracks the cursor exactly; only the others animate.
            .transaction { if isDragging { $0.animation = nil } }
            .gesture(reorderGesture(item.id), including: isGoal || store.editingID == item.id ? .subviews : .all)
    }

    /// The dragged row follows the cursor but stays inside the visible part of the list.
    private func draggedRowTop(_ id: UUID) -> CGFloat {
        let top = dragY - grabOffset
        guard let scroller = autoScroll.scrollView else { return top }
        let visibleTop = scroller.offset - listPadding
        let visibleBottom = visibleTop + scroller.visibleHeight - (rowHeights[.item(id)] ?? 0)
        return min(max(top, visibleTop), max(visibleTop, visibleBottom))
    }

    /// Where a row sits in the list given the current order (computed from row
    /// heights rather than measured, so it's correct the instant the order changes).
    private func layoutMinY(_ id: ListRow.ID) -> CGFloat {
        var y: CGFloat = 0
        for row in store.rows {
            if row.id == id { return y }
            y += rowHeights[row.id] ?? 0
        }
        return y
    }

    /// Drag a row up or down; it moves past another row, or into a section, once the cursor crosses
    /// the middle of that row or header.
    private func reorderGesture(_ id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("viewport"))
            .updating($reorderActive) { _, active, _ in active = true }
            .onChanged { value in
                pointerY = value.location.y
                if store.draggingID != id {
                    store.draggingID = id
                    grabOffset = listY(value.startLocation.y) - layoutMinY(.item(id))
                    autoScroll.start { autoScrollTick(id) }
                }
                followPointer(id)
            }
            .onEnded { _ in endDrag() }
    }

    private func endDrag() {
        autoScroll.stop()
        guard store.draggingID != nil else { return }
        withAnimation(.easeOut(duration: 0.15)) { store.draggingID = nil }
    }

    /// Converts a height in the visible part of the list to one in the whole list.
    private func listY(_ viewportY: CGFloat) -> CGFloat {
        viewportY + (autoScroll.scrollView?.offset ?? 0) - listPadding
    }

    /// Moves the dragged row to the cursor, and past the furthest row whose middle the cursor has crossed.
    private func followPointer(_ id: UUID) {
        let visibleHeight = autoScroll.scrollView?.visibleHeight ?? .greatestFiniteMagnitude
        let y = listY(min(max(pointerY, 0), visibleHeight))
        dragY = listY(pointerY)

        let rows = store.rows.map(\.id)
        guard let from = rows.firstIndex(of: .item(id)) else { return }
        func middle(_ row: ListRow.ID) -> CGFloat { layoutMinY(row) + (rowHeights[row] ?? 0) / 2 }
        let goal = store.goalID.map(ListRow.ID.item)
        if let target = rows[..<from].first(where: { $0 != goal && y < middle($0) }) {
            withAnimation(.easeInOut(duration: 0.15)) { store.move(id, past: target, down: false) }
        } else if let target = rows[(from + 1)...].last(where: { y > middle($0) }) {
            withAnimation(.easeInOut(duration: 0.15)) { store.move(id, past: target, down: true) }
        }
    }

    /// While a dragged row is held near the top or bottom edge, scroll that way: slowly at first,
    /// faster the closer to (or further past) the edge the cursor is.
    private func autoScrollTick(_ id: UUID) {
        // SwiftUI can miss the mouse-up while this timer runs, so check the button directly.
        if NSEvent.pressedMouseButtons & 1 == 0 {
            endDrag()
            listGeneration += 1 // rebuilds the rows, which drops SwiftUI's stuck drag
            return
        }
        guard store.draggingID == id, let scroller = autoScroll.scrollView else { return }
        let zone: CGFloat = 28
        let maxStep: CGFloat = 6 // points per frame
        let height = scroller.visibleHeight
        var step: CGFloat = 0
        if pointerY < zone {
            step = -maxStep * min(1, (zone - pointerY) / zone)
        } else if pointerY > height - zone {
            step = maxStep * min(1, (pointerY - (height - zone)) / zone)
        }
        guard step != 0, scroller.scroll(by: step) else { return }
        followPointer(id)
    }
}

/// Runs the auto-scroll timer during a drag and scrolls the list's NSScrollView.
@MainActor
final class AutoScroller {
    weak var scrollView: NSScrollView?
    private var timer: DispatchSourceTimer?

    func start(_ tick: @escaping @MainActor () -> Void) {
        stop()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16))
        timer.setEventHandler { MainActor.assumeIsolated { tick() } }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}

extension NSScrollView {
    /// How far the list is scrolled down from the top.
    var offset: CGFloat {
        guard let document = documentView else { return 0 }
        let clip = contentView.bounds
        return document.isFlipped ? clip.minY : document.frame.height - clip.maxY
    }

    var visibleHeight: CGFloat { contentView.bounds.height }

    /// Scrolls by `delta` points (positive is down), stopping at either end. Returns whether it moved.
    func scroll(by delta: CGFloat) -> Bool {
        guard let document = documentView else { return false }
        let maxOffset = max(0, document.frame.height - visibleHeight)
        let target = min(max(offset + delta, 0), maxOffset)
        guard abs(target - offset) > 0.01 else { return false }
        let y = document.isFlipped ? target : document.frame.height - visibleHeight - target
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: y))
        reflectScrolledClipView(contentView)
        return true
    }
}

/// Hands over the NSScrollView behind a SwiftUI ScrollView, so a drag can scroll it.
private struct EnclosingScrollView: NSViewRepresentable {
    let found: (NSScrollView?) -> Void

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.found = found
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) { probe.found = found }

    final class Probe: NSView {
        var found: ((NSScrollView?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            found?(enclosingScrollView)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct RowHeightsKey: PreferenceKey {
    static let defaultValue: [ListRow.ID: CGFloat] = [:]
    static func reduce(value: inout [ListRow.ID: CGFloat], nextValue: () -> [ListRow.ID: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A section's name with a chevron; clicking it collapses or expands the section.
private struct SectionHeader: View {
    let section: TodoSection
    @ObservedObject var store: TodoStore

    var body: some View {
        let collapsed = store.collapsed.contains(section)
        Button { store.toggleCollapsed(section) } label: {
            HStack(spacing: 3) {
                Text(section.rawValue)
                    .font(.system(size: 11, weight: .bold))
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(collapsed ? "collapsed" : "expanded")
    }
}

private struct TodoRow: View {
    let item: TodoItem
    let isGoal: Bool
    @ObservedObject var store: TodoStore
    @State private var hovering = false
    /// The text while it's being edited, so the row grows as you type.
    @State private var editText = ""
    /// The last click on the title: where it was, and whether it was a single, double or triple click.
    @State private var click = TitleClick()

    private var editing: Bool { store.editingID == item.id }

    var body: some View {
        // Top-aligned so the checkbox, star and ✕ sit on a long title's first line.
        HStack(alignment: .top, spacing: 8) {
            Button { store.toggle(item.id) } label: {
                Image(systemName: item.done ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.gray)
                    .frame(height: TitleField.lineHeight)
            }
            .buttonStyle(.plain)

            // One click edits with the caret where you clicked; the field itself takes clicks only while editing.
            TitleField(title: item.title, text: $editText, editing: editing, click: click,
                       font: .systemFont(ofSize: 13, weight: isGoal ? .semibold : .regular),
                       done: item.done, onCommit: commitEdit)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { location in
                    // A fast double or triple click's later clicks can arrive here before the field has taken focus.
                    let count = NSApp.currentEvent?.clickCount ?? 1
                    if !editing || count >= 2 {
                        click = TitleClick(number: click.number + 1, count: count, point: location)
                    }
                    guard !editing else { return }
                    editText = item.title
                    store.editingID = item.id
                }

            // Star = "this is my top goal". Always visible on the goal, on hover otherwise.
            Button { store.toggleGoal(item.id) } label: {
                Image(systemName: isGoal ? "star.fill" : "star")
                    .font(.system(size: 12))
                    .foregroundStyle(isGoal ? Color.orange : Color.secondary)
                    .frame(height: TitleField.lineHeight)
            }
            .buttonStyle(.plain)
            .help(isGoal ? "Remove as top goal" : "Set as top goal")
            .opacity(isGoal || hovering ? 1 : 0)

            Button { store.delete(item.id) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(height: TitleField.lineHeight)
            }
            .buttonStyle(.plain)
            .help("Delete")
            .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(hovering ? Color.black.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func commitEdit(_ text: String) {
        store.rename(item.id, to: text)
        if store.editingID == item.id { store.editingID = nil }
    }
}

private struct TitleClick {
    var number = 0 // goes up with each click, to tell them apart
    var count = 1
    var point = CGPoint.zero
}

/// A row's title: wraps onto as many lines as it needs, and edits in place, growing as you type.
private struct TitleField: NSViewRepresentable {
    let title: String
    @Binding var text: String
    let editing: Bool
    let click: TitleClick
    let font: NSFont
    let done: Bool
    let onCommit: (String) -> Void

    /// Height of one line of a title, for lining the row's buttons up with the first line.
    static let lineHeight: CGFloat = {
        let cell = NSTextFieldCell(textCell: "A")
        cell.font = .systemFont(ofSize: 13)
        return ceil(cell.cellSize.height)
    }()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TitleTextField {
        let field = TitleTextField(wrappingLabelWithString: "")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.appearance = NSAppearance(named: .aqua) // the popup is always light
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.maximumNumberOfLines = 0
        field.lineBreakMode = .byWordWrapping
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: TitleTextField, context: Context) {
        context.coordinator.parent = self
        if !editing, field.currentEditor() != nil {
            // Editing was cancelled (Escape): drop the changes. This has to come before isEditable = false,
            // which would save them.
            context.coordinator.cancelled = true
            field.abortEditing()
            context.coordinator.cancelled = false
        }
        field.font = font
        field.interactive = editing
        field.isEditable = editing
        field.isSelectable = editing

        if editing {
            if field.currentEditor() != nil {
                // After this update: finding the clicked word lays out the text, which SwiftUI can't have mid-update.
                DispatchQueue.main.async {
                    guard let editor = field.currentEditor() as? NSTextView else { return }
                    context.coordinator.applyClick(to: editor, in: field)
                }
                return
            }
            guard !context.coordinator.focusing else { return }
            field.attributedStringValue = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            // Focus after this update: ending another row's edit changes the store.
            context.coordinator.focusing = true
            DispatchQueue.main.async {
                context.coordinator.focusing = false
                guard let window = field.window, field.currentEditor() == nil, window.makeFirstResponder(field),
                      let editor = field.currentEditor() as? NSTextView else { return }
                context.coordinator.applyClick(to: editor, in: field)
            }
        } else {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: done ? NSColor.secondaryLabelColor : NSColor.labelColor,
            ]
            if done { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            field.attributedStringValue = NSAttributedString(string: title, attributes: attributes)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: TitleTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? 200
        // SwiftUI sizes the field's alignment rect; its frame, where the text wraps, is wider by these insets.
        let insets = field.alignmentRectInsets
        let drawnWidth = width + insets.left + insets.right
        func height(_ string: String) -> CGFloat {
            let cell = NSTextFieldCell(textCell: string)
            cell.font = font
            cell.wraps = true
            cell.lineBreakMode = .byWordWrapping
            return cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: drawnWidth, height: .greatestFiniteMagnitude)).height
        }
        let h = max(height(editing ? text : title), height("A"))
        return CGSize(width: width, height: ceil(h))
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TitleField
        var cancelled = false
        var focusing = false
        private var appliedClick: Int

        init(_ parent: TitleField) {
            self.parent = parent
            appliedClick = parent.click.number
        }

        /// Does what the row's latest click asks, once: places the caret, selects the word (double click)
        /// or selects the whole title (triple click). Clicks on a focused field go to the editor itself.
        func applyClick(to editor: NSTextView, in field: NSTextField) {
            let click = parent.click
            guard click.number != appliedClick else { return }
            appliedClick = click.number
            if click.count >= 3 { return editor.selectAll(nil) }

            let inField = NSPoint(x: click.point.x, y: field.isFlipped ? click.point.y : field.bounds.height - click.point.y)
            let point = editor.convert(inField, from: field)
            let caret = editor.characterIndexForInsertion(at: point)
            let length = (editor.string as NSString).length
            guard click.count == 2, length > 0, let window = editor.window else {
                return editor.setSelectedRange(NSRange(location: caret, length: 0))
            }
            // The letter under the cursor; the caret position can be on the far side of it, in the next word.
            let letter = editor.characterIndex(for: window.convertPoint(toScreen: editor.convert(point, to: nil)))
            let index = min(letter == NSNotFound ? caret : letter, length - 1)
            editor.setSelectedRange(editor.selectionRange(forProposedRange: NSRange(location: index, length: 0), granularity: .selectByWord))
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            // Titles are one line: pasted line breaks become spaces.
            if let editor = field.currentEditor() as? NSTextView, editor.string.rangeOfCharacter(from: .newlines) != nil {
                let selection = editor.selectedRanges
                editor.string = editor.string.components(separatedBy: .newlines).joined(separator: " ")
                editor.selectedRanges = selection
            }
            parent.text = field.stringValue
        }

        func controlTextDidEndEditing(_ note: Notification) {
            guard !cancelled, let field = note.object as? NSTextField else { return }
            parent.onCommit(field.stringValue)
        }

        // Return saves, including Option-Return and Control-Return (which would otherwise start a new line).
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let newlines = [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                            #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertParagraphSeparator(_:))]
            guard newlines.contains(selector) else { return false }
            control.window?.makeFirstResponder(nil)
            return true
        }
    }
}

/// Lets clicks through to the row (for click-to-edit and dragging) except while it's being edited.
final class TitleTextField: NSTextField {
    var interactive = false
    override func hitTest(_ point: NSPoint) -> NSView? { interactive ? super.hitTest(point) : nil }
    override var acceptsFirstResponder: Bool { interactive && super.acceptsFirstResponder }
}

/// The field editor for row titles.
final class TitleFieldEditor: NSTextView {
    // Paste multi-line text as one line (as a normal insert, so ⌘Z undoes it).
    override func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return super.paste(sender) }
        insertText(text.components(separatedBy: .newlines).joined(separator: " "), replacementRange: selectedRange())
    }
}
