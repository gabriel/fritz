import Foundation
import FritzChatCore

enum DownloadFilter: String, CaseIterable {
    case all = "All Download States"
    case downloaded = "Downloaded"
    case notDownloaded = "Not Downloaded"
}

enum LocalModelLayout: String, CaseIterable {
    case list = "List"
    case families = "Families"
}

struct LocalModelSort: SortComparator, Codable {
    enum Column: String, Codable, CaseIterable {
        case name, released, download, memory, context, status

        var title: String {
            switch self {
            case .name: "Model"
            case .released: "Released"
            case .download: "Download"
            case .memory: "Est. RAM"
            case .context: "Context"
            case .status: "Status"
            }
        }
    }

    let column: Column
    var order: SortOrder = .forward

    func compare(_ lhs: LocalModelRow, _ rhs: LocalModelRow) -> ComparisonResult {
        switch column {
        case .name: compareValues(lhs.name, rhs.name, using: { $0.localizedStandardCompare($1) })
        case .released: compareValues(lhs.releaseDate, rhs.releaseDate)
        case .status: compareValues(lhs.status, rhs.status, using: { $0.localizedStandardCompare($1) })
        case .download: compareValues(lhs.downloadBytes, rhs.downloadBytes)
        case .memory: compareValues(lhs.memoryBytes, rhs.memoryBytes)
        case .context: compareValues(lhs.contextValue, rhs.contextValue)
        }
    }
}

/// Compute one inventory for both layouts. Filtering before ranking keeps
/// picks relevant and ensures a random choice can never escape the results.
struct LocalModelResults {
    struct Group: Identifiable {
        enum ID: Hashable { case picks, models, family(String) }
        let id: ID
        let title: String?
        let rows: [LocalModelRow]
    }

    let groups: [Group]
    var rows: [LocalModelRow] { groups.flatMap(\.rows) }

    init(_ rows: [LocalModelRow], hardware: LocalModelHardware, layout: LocalModelLayout = .list,
         sort: [LocalModelSort] = [], query: String = "", archive: Bool = false,
         capabilities: Set<String> = [], runnable: Bool = false, abliterated: Bool = false,
         download: DownloadFilter = .all) {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = rows.filter { row in
            let model = row.descriptor
            let archived = model?.belongsInArchive(installed: row.installed == true || row.isRunning) ?? false
            guard archived == archive, row.matches(search), capabilities.isSubset(of: row.capabilities) else { return false }
            if runnable {
                guard let model, hardware.canRun(memoryGB: model.memoryGB, requiresMetal: model.requiresMetal)
                else { return false }
            }
            if abliterated && model?.isAbliterated != true { return false }
            if archive { return true }
            switch download {
            case .all: return true
            case .downloaded: return row.installed == true
            case .notDownloaded: return row.installed == false
            }
        }

        let ordered: [LocalModelRow]
        if sort.isEmpty {
            let (picks, rest) = hardware.recommendations(from: matches) { $0.descriptor }
            if layout == .list, search.isEmpty, !archive, !picks.isEmpty {
                var result = [Group(id: .picks, title: "Picks for this Mac", rows: picks)]
                if !rest.isEmpty { result.append(Group(id: .models, title: "More models", rows: rest)) }
                groups = result
                return
            }
            ordered = picks + rest
        } else {
            ordered = matches.sorted(using: sort + [LocalModelSort(column: .name)])
        }

        if layout == .families {
            let byFamily = Dictionary(grouping: ordered) { $0.family.lowercased() }
            var seen = Set<String>()
            groups = ordered.compactMap { row in
                let key = row.family.lowercased()
                guard seen.insert(key).inserted, let family = byFamily[key] else { return nil }
                return Group(id: .family(key), title: row.family, rows: family)
            }
        } else {
            groups = ordered.isEmpty ? [] : [Group(id: .models, title: nil, rows: ordered)]
        }
    }

    func randomID(excluding selection: String?) -> String? {
        rows.map(\.id).filter { $0 != selection }.randomElement()
    }
}
