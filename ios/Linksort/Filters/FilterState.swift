import Foundation
import Observation
import LinksortKit

/// Persists the per-context settings the web app keeps in localStorage:
/// `filters.sort`, `filters.group` (keyed by `folderId + tagPath`, with a `root`
/// default) and `viewSetting`, plus sidebar section collapse state.
struct FilterPersistence {
    static let sortKey = "filters.sort"
    static let groupKey = "filters.group"
    static let viewKey = "viewSetting"
    static let chatVisibleKey = "isChatVisible"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func dict(_ key: String) -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    private func value(_ key: String, index: String, fallback: String) -> String {
        let d = dict(key)
        return d[index] ?? d["root"] ?? fallback
    }

    private func set(_ key: String, index: String, value: String) {
        var d = dict(key)
        d[index] = value
        defaults.set(d, forKey: key)
    }

    func sort(for index: String) -> LinkSortOrder {
        LinkSortOrder(rawValue: value(Self.sortKey, index: index, fallback: LinkSortOrder.newestFirst.rawValue)) ?? .newestFirst
    }

    func setSort(_ sort: LinkSortOrder, for index: String) {
        set(Self.sortKey, index: index, value: sort.rawValue)
    }

    func group(for index: String) -> GroupBy {
        GroupBy(rawValue: value(Self.groupKey, index: index, fallback: GroupBy.none.rawValue)) ?? .none
    }

    func setGroup(_ group: GroupBy, for index: String) {
        set(Self.groupKey, index: index, value: group.rawValue)
    }

    func view(for index: String) -> ViewSetting {
        ViewSetting(rawValue: value(Self.viewKey, index: index, fallback: ViewSetting.tiles.rawValue)) ?? .tiles
    }

    func setView(_ view: ViewSetting, for index: String) {
        set(Self.viewKey, index: index, value: view.rawValue)
    }

    func isSectionOpen(_ title: String) -> Bool {
        let key = "sidebar-section-\(title.replacingOccurrences(of: " ", with: "-"))"
        return defaults.object(forKey: key) as? Bool ?? true
    }

    func setSectionOpen(_ title: String, _ open: Bool) {
        let key = "sidebar-section-\(title.replacingOccurrences(of: " ", with: "-"))"
        defaults.set(open, forKey: key)
    }

    var isChatVisible: Bool {
        defaults.object(forKey: Self.chatVisibleKey) as? Bool ?? true
    }

    func setChatVisible(_ visible: Bool) {
        defaults.set(visible, forKey: Self.chatVisibleKey)
    }
}

/// Equivalent of `useFilters()` + `useViewSetting()`.
@MainActor
@Observable
final class FilterState {
    let persistence: FilterPersistence

    // Query-string filters
    var page: Int = 0
    var search: String = ""
    var favorite: Bool = false
    var annotated: Bool = false
    var folderId: String = Folder.rootID
    var tagPath: String = ""
    var userTag: String = ""

    // Local-storage settings (read through persistence, cached for observation)
    private(set) var sort: LinkSortOrder = .newestFirst
    private(set) var group: GroupBy = .none
    private(set) var view: ViewSetting = .tiles

    init(persistence: FilterPersistence = FilterPersistence()) {
        self.persistence = persistence
        reloadSettings()
    }

    /// `folderId + tagPath`
    var contextIndex: String { folderId + tagPath }

    private func reloadSettings() {
        sort = persistence.sort(for: contextIndex)
        group = persistence.group(for: contextIndex)
        view = persistence.view(for: contextIndex)
    }

    var query: LinkQuery {
        LinkQuery(page: page, sort: sort, search: search, favorite: favorite, annotated: annotated, folderId: folderId, tagPath: tagPath, userTag: userTag)
    }

    var sortDirectionLabel: String { sort.label }
    var groupName: String { group.rawValue }
    var isSearching: Bool { !search.isEmpty }
    var isViewingTag: Bool { !tagPath.isEmpty }
    var isViewingUserTag: Bool { !userTag.isEmpty }
    var isRootFolder: Bool { folderId == Folder.rootID }

    // MARK: Header title (`Header.jsx`)

    func headerTitle(folderName: String) -> String {
        if isSearching && favorite {
            return "Searching for \"\(search)\" among favorites in \(folderName)"
        } else if isSearching {
            return "Searching for \"\(search)\" in \(folderName)"
        } else if favorite {
            return "Favorites in \(isViewingTag ? tagPath : folderName)"
        } else if annotated {
            return folderName.isEmpty || folderName == "All" ? "Notes & highlights" : "Notes & highlights in \(folderName)"
        } else if isViewingUserTag {
            return userTag
        } else {
            return isViewingTag ? tagPath : folderName
        }
    }

    // MARK: Mutations (`useFilters` handlers)

    func toggleSort() {
        sort = sort.toggled
        persistence.setSort(sort, for: contextIndex)
    }

    func toggleGroup() {
        group = group.next
        persistence.setGroup(group, for: contextIndex)
    }

    func setView(_ v: ViewSetting) {
        view = v
        persistence.setView(v, for: contextIndex)
    }

    func toggleFavorites() {
        favorite.toggle()
    }

    func toggleAnnotations() {
        annotated.toggle()
    }

    func goToNextPage() {
        page += 1
    }

    func goToPrevPage() {
        page = max(0, page - 1)
    }

    /// `makeFolderLink`: folder, clears tag & usertag, resets page.
    func goToFolder(_ id: String) {
        folderId = id
        tagPath = ""
        userTag = ""
        page = 0
        reloadSettings()
    }

    /// `makeTagLink`: tag, folder=root (keeps the other params).
    func goToTag(_ path: String) {
        tagPath = path
        folderId = Folder.rootID
        page = 0
        reloadSettings()
    }

    /// `/?usertag=…` — a fresh query with only the user tag set.
    func goToUserTag(_ tag: String) {
        userTag = tag
        tagPath = ""
        folderId = Folder.rootID
        favorite = false
        annotated = false
        search = ""
        page = 0
        reloadSettings()
    }

    func setSearch(_ q: String) {
        search = q
        page = 0
    }

    func clearSearch() {
        setSearch("")
    }

    /// Back to `/` with no filters (logo tap).
    func resetAll() {
        page = 0
        search = ""
        favorite = false
        annotated = false
        folderId = Folder.rootID
        tagPath = ""
        userTag = ""
        reloadSettings()
    }
}
