import Foundation
import Combine

/// The named groups below the unsorted tasks, in display order.
enum TodoSection: String, Codable, CaseIterable {
    case focus
    case later
    case longTerm = "long-term"
}

struct TodoItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var done = false
    /// nil means unsorted.
    var section: TodoSection?
}

/// One line of the popup's list: a task or a section's header.
enum ListRow: Identifiable, Equatable {
    case item(TodoItem)
    case header(TodoSection)

    enum ID: Hashable {
        case item(UUID)
        case header(TodoSection)
    }

    var id: ID {
        switch self {
        case .item(let item): .item(item.id)
        case .header(let section): .header(section)
        }
    }
}

/// Holds the checklist and the goal, and writes them to disk on every change
/// so everything survives quitting the app and restarting the Mac.
@MainActor
final class TodoStore: ObservableObject {
    @Published var items: [TodoItem] = [] { didSet { save() } }
    /// The one item marked as the top goal (shown in the middle of the menu bar).
    @Published var goalID: UUID? { didSet { save() } }
    @Published var collapsed: Set<TodoSection> = [] { didSet { save() } }
    /// The item being dragged in the popup (not saved).
    @Published var draggingID: UUID?
    /// The item currently being renamed in the popup (not saved).
    @Published var editingID: UUID?

    private let fileURL: URL
    private var loading = false

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("menubar-todo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("todos.json")
        load()
    }

    var goal: TodoItem? { items.first { $0.id == goalID } }

    /// The list as shown: the goal, the unsorted tasks, then each section's header and tasks.
    /// A collapsed section hides its tasks, except one that's being dragged.
    var rows: [ListRow] {
        let others = items.filter { $0.id != goalID }
        var rows = (goal.map { [$0] } ?? []).map(ListRow.item)
        rows += others.filter { $0.section == nil }.map(ListRow.item)
        for section in TodoSection.allCases {
            rows.append(.header(section))
            rows += others
                .filter { $0.section == section && (!collapsed.contains(section) || $0.id == draggingID) }
                .map(ListRow.item)
        }
        return rows
    }

    /// Titles are one line (pasted text can bring line breaks along), trimmed.
    private func clean(_ title: String) -> String {
        title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    func add(_ title: String) {
        let trimmed = clean(title)
        guard !trimmed.isEmpty else { return }
        items.append(TodoItem(title: trimmed))
    }

    func toggle(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].done.toggle()
    }

    func rename(_ id: UUID, to title: String) {
        let trimmed = clean(title)
        guard !trimmed.isEmpty, let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].title = trimmed
    }

    /// Moves an item to just below (`down`) or just above another row, joining the section it lands in.
    func move(_ id: UUID, past row: ListRow.ID, down: Bool) {
        var list = items // edited as a copy, so the file is saved once
        guard let from = list.firstIndex(where: { $0.id == id }) else { return }
        var item = list.remove(at: from)
        switch row {
        case .item(let target):
            guard target != goalID, let to = list.firstIndex(where: { $0.id == target }) else { return }
            item.section = list[to].section
            list.insert(item, at: down ? to + 1 : to)
        case .header(let section) where down:
            item.section = section
            list.insert(item, at: 0)
        case .header(let section):
            // Above a header is the end of the group before it.
            item.section = TodoSection.allCases.prefix { $0 != section }.last
            list.append(item)
        }
        items = list
    }

    func toggleCollapsed(_ section: TodoSection) {
        collapsed.formSymmetricDifference([section])
    }

    func delete(_ id: UUID) {
        if goalID == id { goalID = nil }
        items.removeAll { $0.id == id }
    }

    func toggleGoal(_ id: UUID) {
        goalID = (goalID == id) ? nil : id
    }

    // MARK: Persistence

    private struct Snapshot: Codable {
        var items: [TodoItem]
        var goalID: UUID?
        var collapsed: Set<TodoSection>?
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        loading = true
        items = snap.items
        goalID = snap.goalID
        collapsed = snap.collapsed ?? []
        loading = false
    }

    private func save() {
        guard !loading else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(Snapshot(items: items, goalID: goalID, collapsed: collapsed)) else { return }
        // Atomic write so a crash or power loss mid-save can't corrupt the file.
        try? data.write(to: fileURL, options: .atomic)
    }
}
