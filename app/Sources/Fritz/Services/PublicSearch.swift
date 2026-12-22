import Foundation
import Fritz

enum APICategory: String, CaseIterable {
    case audio = "Voice & Audio"
    case languages = "Languages"
    case web = "Web Search"
    case news = "News"
    case workspace = "Workspace"
    case weather = "Weather"
    case food = "Food & Nutrition"
    case finance = "Markets"
    case sports = "Sports"
    case shopping = "Shopping"
    case reference = "Books & Reference"
    case research = "Science & Research"
    case places = "Places"
    case culture = "Arts & Entertainment"
    case developer = "Developer Tools"
    case productivity = "Productivity"
    case messaging = "Messaging"
    case chat = "Language Models"
    case decision = "Decision Models"
}

/// Only the query value comes from chat. Each service fixes its endpoint and result fields.
struct PublicSearch: Identifiable {
    let id: DesktopIntegrations.Tool
    let name: String
    let category: APICategory
    let topic: String
    let endpoint: String
    let parameter: String
    let results: String
    let fields: [String]

    static let all: [Self] = [
        .init(id: .wikipedia, name: "Wikipedia", category: .reference, topic: "English encyclopedia articles",
              endpoint: "https://en.wikipedia.org/w/api.php?action=query&list=search&format=json&srlimit=5&srprop=snippet",
              parameter: "srsearch", results: "query.search", fields: ["title", "pageid", "snippet"]),
        .init(id: .wikidata, name: "Wikidata", category: .reference, topic: "entities and identifiers",
              endpoint: "https://www.wikidata.org/w/api.php?action=wbsearchentities&format=json&language=en&limit=5",
              parameter: "search", results: "search", fields: ["label", "description", "id", "concepturi"]),
        .init(id: .openLibrary, name: "Open Library", category: .reference, topic: "books and authors",
              endpoint: "https://openlibrary.org/search.json?limit=5&fields=key,title,author_name,first_publish_year",
              parameter: "q", results: "docs", fields: ["title", "author_name", "first_publish_year", "key"]),
        .init(id: .libraryOfCongress, name: "Library of Congress", category: .reference, topic: "historical records and collections",
              endpoint: "https://www.loc.gov/search/?fo=json&c=5",
              parameter: "q", results: "results", fields: ["title", "date", "url", "description"]),
        .init(id: .crossref, name: "Crossref", category: .research, topic: "scholarly articles and DOIs",
              endpoint: "https://api.crossref.org/works?rows=5&select=title,publisher,DOI,URL",
              parameter: "query", results: "message.items", fields: ["title", "publisher", "DOI", "URL"]),
        .init(id: .europePMC, name: "Europe PMC", category: .research, topic: "biomedical literature",
              endpoint: "https://www.ebi.ac.uk/europepmc/webservices/rest/search?format=json&pageSize=5",
              parameter: "query", results: "resultList.result", fields: ["title", "authorString", "journalTitle", "pubYear", "doi", "pmid"]),
        .init(id: .gbif, name: "GBIF", category: .research, topic: "species and taxonomy",
              endpoint: "https://api.gbif.org/v1/species/search?limit=5",
              parameter: "q", results: "results", fields: ["scientificName", "canonicalName", "rank", "kingdom", "family", "key"]),
        .init(id: .openMeteo, name: "Open-Meteo", category: .places, topic: "city coordinates and time zones",
              endpoint: "https://geocoding-api.open-meteo.com/v1/search?count=5",
              parameter: "name", results: "results", fields: ["name", "admin1", "country", "latitude", "longitude", "timezone"]),
        .init(id: .artInstitute, name: "Art Institute of Chicago", category: .culture, topic: "artworks and artists",
              endpoint: "https://api.artic.edu/api/v1/artworks/search?limit=5&fields=id,title,artist_display,date_display,api_link",
              parameter: "q", results: "data", fields: ["title", "artist_display", "date_display", "api_link"]),
        .init(id: .itunes, name: "iTunes", category: .culture, topic: "music, movies and podcasts",
              endpoint: "https://itunes.apple.com/search?limit=5",
              parameter: "term", results: "results", fields: ["kind", "trackName", "collectionName", "artistName", "releaseDate", "trackViewUrl", "collectionViewUrl"]),
        .init(id: .tvmaze, name: "TVmaze", category: .culture, topic: "television series",
              endpoint: "https://api.tvmaze.com/search/shows",
              parameter: "q", results: "", fields: ["show.name", "show.premiered", "show.status", "show.genres", "show.url"]),
        .init(id: .musicBrainz, name: "MusicBrainz", category: .culture, topic: "recording artists and bands",
              endpoint: "https://musicbrainz.org/ws/2/artist/?fmt=json&limit=5",
              parameter: "query", results: "artists", fields: ["name", "type", "country", "disambiguation", "id"]),
        .init(id: .github, name: "GitHub", category: .developer, topic: "public software repositories",
              endpoint: "https://api.github.com/search/repositories?per_page=5",
              parameter: "q", results: "items", fields: ["full_name", "description", "language", "stargazers_count", "html_url"]),
        .init(id: .npm, name: "npm", category: .developer, topic: "JavaScript packages",
              endpoint: "https://registry.npmjs.org/-/v1/search?size=5",
              parameter: "text", results: "objects", fields: ["package.name", "package.description", "package.version", "package.links.npm"]),
        .init(id: .stackOverflow, name: "Stack Overflow", category: .developer, topic: "programming questions",
              endpoint: "https://api.stackexchange.com/2.3/search/advanced?site=stackoverflow&pagesize=5",
              parameter: "q", results: "items", fields: ["title", "score", "is_answered", "link"]),
        .init(id: .hackerNews, name: "Hacker News", category: .developer, topic: "technology news stories via Algolia",
              endpoint: "https://hn.algolia.com/api/v1/search?tags=story&hitsPerPage=5",
              parameter: "query", results: "hits", fields: ["title", "url", "author", "points", "objectID"]),
    ]

    func search(_ query: String, using transport: APITransport) async throws -> [[String: String]] {
        let request = try APITransport.request(endpoint, parameter: parameter, query: query)
        let data = try await transport.fetch(request, service: name)
        let root = try? JSONSerialization.jsonObject(with: data)
        // Open-Meteo omits results for a search without matches.
        if id == .openMeteo, let object = root as? [String: Any],
           object["results"] == nil, object["generationtime_ms"] != nil { return [] }
        return try APIRecords(name: name, results: results, fields: fields).read(root)
    }
}

struct APIRecords {
    let name: String
    let results: String
    let fields: [String]

    func read(_ root: Any?, single: Bool = false, excluding secret: String? = nil) throws -> [[String: String]] {
        let records = Self.value(results, in: root)
        let rows: [[String: Any]]
        if single, let record = records as? [String: Any] {
            rows = [record]
        } else if let array = records as? [[String: Any]] {
            rows = array
        } else {
            throw AgentFailure(message: "\(name) returned an unexpected response.")
        }
        return try rows.prefix(5).map { row in
            var record: [String: String] = [:]
            for field in fields {
                let text: String
                switch Self.value(field, in: row) {
                case let string as String: text = string
                case let number as NSNumber: text = number.stringValue
                case let strings as [String]: text = strings.prefix(5).joined(separator: ", ")
                default: continue
                }
                if let secret, text.contains(secret) {
                    throw AgentFailure(message: "The service returned sensitive information. The response was discarded.")
                }
                record[field] = String(text.unicodeScalars.prefix(350))
            }
            guard !record.isEmpty else { throw AgentFailure(message: "\(name) returned an unrecognized result.") }
            return record
        }
    }

    static func value(_ path: String, in root: Any?) -> Any? {
        // Notion's title property has a workspace-defined name.
        if path == "pageTitle", let properties = (root as? [String: Any])?["properties"] as? [String: Any] {
            let title = properties.values.compactMap { ($0 as? [String: Any])?["title"] as? [[String: Any]] }.first
            return title?.compactMap { $0["plain_text"] as? String }.joined()
        }
        return path.split(separator: ".").reduce(root) { value, part in
            if let array = value as? [Any], let index = Int(part), array.indices.contains(index) {
                return array[index]
            }
            return (value as? [String: Any])?[String(part)]
        }
    }
}
