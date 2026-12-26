import Fritz
@testable import FritzChatUI
import XCTest

final class LocalModelResultsTests: XCTestCase {
    private let mac = LocalModelHardware(memoryGB: 32, appleSilicon: true, chip: "Apple M2 Pro")

    // Synthetic pins keep the ranking independent of future catalog releases.
    private func row(_ id: String, family: String? = nil, memory: Int = 8, released: String? = nil,
                     passed: Int? = nil, archived: Bool = false, verified: Bool? = nil, tested: Bool = false,
                     installed: Bool = false, running: Bool = false, capabilities: [String] = [],
                     category: AIModelCategory = .llm, state: LocalModelInstallState? = nil,
                     weights: UInt64? = nil, cache: UInt64? = nil) throws -> LocalModelRow {
        var properties: [String: Any] = [
            "id": id, "name": id, "family": family ?? id, "size": memory * 1_000_000_000,
            "memory_gb": memory, "category": category.rawValue, "archived": archived,
            "license_url": "https://example.com/license", "capabilities": capabilities,
        ]
        if let weights { properties["size"] = weights }
        if let cache {
            properties["kv_cache_estimate"] = ["tokens": 262_144, "standard_bytes": cache] as [String: Any]
        }
        if let verified { properties["runtime_verified"] = verified }
        if let released { properties["release_date"] = released }
        if let passed {
            let tasks = ["handoff", "revision", "departure"]
            properties["local_evaluation"] = ["suite": "2026-12-14", "passed": Array(tasks.prefix(passed))] as [String: Any]
        }
        if tested {
            properties["hardware_verifications"] = [[
                "chip": "Apple M2 Pro", "memory_gb": 32, "verified_at": "2026-12-01", "context_tokens": 32768,
                "measurements": [["app": "Hancho", "kv_cache": "standard",
                                  "start_available_gib": 20, "minimum_available_gib": 4]],
            ]] as [[String: Any]]
        }
        let data = try JSONSerialization.data(withJSONObject: properties)
        let pin = try JSONDecoder().decode(NativeModelDescriptor.self, from: data)
        return LocalModelRow(id: id, name: id, help: "", descriptor: pin, status: nil,
                             isRunning: running, installed: installed, isChat: category == .llm, download: state)
    }

    func testCompatiblePinsWithChatEvidenceRankAheadOfRecency() throws {
        let rows = try [
            row("Too large", memory: 48, released: "2026-12-25", passed: 3),
            row("New", released: "2026-12-24"),
            row("One", passed: 1), row("Zero", passed: 0),
            row("Two", passed: 2), row("Recent", released: "2026-12-20", passed: 3),
            row("Measured", released: "2026-01-01", passed: 3, tested: true),
        ]
        let list = LocalModelResults(rows, hardware: mac)
        XCTAssertEqual(list.groups.map(\.id), [.picks, .models])
        XCTAssertEqual(list.groups.first?.rows.map(\.id), ["Measured", "Recent"])
        XCTAssertEqual(list.groups.last?.rows.map(\.id), ["Two", "New", "One", "Zero", "Too large"])

        // Neither a similar chip nor a different memory configuration earns a match.
        for other in [LocalModelHardware(memoryGB: 32, appleSilicon: true, chip: "Apple M2"),
                      LocalModelHardware(memoryGB: 64, appleSilicon: true, chip: "Apple M2 Pro"),
                      LocalModelHardware(memoryGB: 32, appleSilicon: true)] {
            let result = LocalModelResults(Array(rows.suffix(2)), hardware: other)
            XCTAssertEqual(result.rows.map(\.id), ["Recent", "Measured"])
        }
    }

    func testReferenceWindowMustFitTheBudgetForPicksAndRunnable() throws {
        // This 31.8 GiB estimate rounds to 32G. The recommended Mac size is
        // the same as the smaller model's, but its cache is much larger.
        let rows = try [
            row("Large cache", memory: 32, passed: 3, weights: 16_810_000_000, cache: 17_336_762_368),
            row("Small cache", memory: 32, passed: 3, weights: 16_810_000_000, cache: 275_873_792),
        ]
        let list = LocalModelResults(rows, hardware: mac)
        XCTAssertEqual(list.groups.map(\.id), [.picks, .models])
        XCTAssertEqual(list.groups.first?.rows.map(\.id), ["Small cache"])
        XCTAssertEqual(list.groups.last?.rows.map(\.id), ["Large cache"])
        for layout in LocalModelLayout.allCases {
            let filtered = LocalModelResults(rows, hardware: mac, layout: layout, runnable: true)
            XCTAssertEqual(filtered.rows.map(\.id), ["Small cache"])
        }
    }

    func testFitChecksSystemAndMetalHeadroomBeforeShowingHardwareResults() throws {
        let gib: UInt64 = 1 << 30
        let model = try XCTUnwrap(row("Measured", memory: 32, tested: true, weights: 15 * gib, cache: 3 * gib).descriptor)
        func fit(available: UInt64, workingSet: UInt64 = 25, allocated: UInt64 = 0) -> LocalModelHardware.Fit {
            let hardware = LocalModelHardware(memoryGB: 32, appleSilicon: true, chip: "Apple M2 Pro",
                availableMemoryBytes: available * gib, recommendedWorkingSetBytes: workingSet * gib,
                allocatedMetalBytes: allocated * gib)
            return hardware.fit(for: model)
        }
        // 18 GiB fits each budget independently, even though their reserves
        // would leave too little memory if subtracted from a single pool.
        XCTAssertEqual(fit(available: 21), .likely)
        XCTAssertEqual(fit(available: 20), .reducedContext)
        XCTAssertEqual(fit(available: 17), .insufficientMemory)
        XCTAssertEqual(fit(available: 32, workingSet: 24), .reducedContext)
        XCTAssertEqual(fit(available: 32, allocated: 4), .insufficientMemory)
        XCTAssertEqual(fit(available: 1), .insufficientMemory)
        XCTAssertEqual(fit(available: 32, allocated: 30), .insufficientMemory)

        let weightsOnly = try XCTUnwrap(row("Imported", weights: 24 * gib).descriptor)
        XCTAssertEqual(mac.fit(for: weightsOnly), .insufficientMemory)
        let smallMac = LocalModelHardware(memoryGB: 16, appleSilicon: true, recommendedWorkingSetBytes: 12 * gib)
        let smallModel = try XCTUnwrap(row("Small", weights: 8 * gib).descriptor)
        XCTAssertEqual(smallMac.fit(for: smallModel), .insufficientMemory)
    }

    func testPicksAreDiverseAndFamiliesPreserveEveryVariant() throws {
        let rows = try [
            row("A1", family: "Alpha", passed: 3), row("A2", family: " alpha ", passed: 3),
            row("B", passed: 3), row("C", passed: 3), row("D", passed: 3),
        ]
        let list = LocalModelResults(rows, hardware: mac)
        XCTAssertEqual(list.groups.first?.rows.map(\.id), ["A1", "B", "C"])
        XCTAssertEqual(list.groups.last?.rows.map(\.id), ["A2", "D"])
        let families = LocalModelResults(rows, hardware: mac, layout: .families)
        XCTAssertEqual(families.groups.map(\.title), ["Alpha", "B", "C", "D"])
        XCTAssertEqual(families.groups.first?.rows.map(\.id), ["A1", "A2"])
        XCTAssertEqual(families.rows.map(\.id).sorted(), list.rows.map(\.id).sorted())
        XCTAssertEqual(families.rows.count, rows.count)
    }

    func testMissingTestsAndNonChatEntriesNeverCreatePicks() throws {
        let rows = try [row("Unscored"), row("Failed runtime", passed: 3, verified: false),
                        row("Decision", passed: 3, category: .decision), row("Oversized", memory: 64, passed: 3)]
        let list = LocalModelResults(rows, hardware: mac)
        XCTAssertEqual(list.groups.map(\.id), [.models])
        XCTAssertEqual(list.rows.count, rows.count)
        let noMetal = LocalModelHardware(memoryGB: 32, appleSilicon: false, metalAvailable: false)
        let filtered = LocalModelResults(rows, hardware: noMetal, runnable: true)
        XCTAssertEqual(filtered.rows.map(\.id), ["Decision"])
        XCTAssertNil(filtered.randomID(excluding: "Decision"))
    }

    func testFilteringAndShuffleUseOnlyVisibleRows() throws {
        let rows = try [
            row("A", family: "Example", installed: true, capabilities: ["Reasoning", "Vision"]),
            row("B", family: "Example", capabilities: ["Reasoning", "Vision"]),
            row("C", family: "Example", memory: 64, capabilities: ["Reasoning", "Vision"]),
            row("D", family: "Example", capabilities: ["Reasoning"]),
            row("E", capabilities: ["Reasoning", "Vision"]),
        ]
        for layout in LocalModelLayout.allCases {
            let result = LocalModelResults(rows, hardware: mac, layout: layout, query: " example \n",
                                           capabilities: ["Reasoning", "Vision"], runnable: true)
            XCTAssertEqual(result.rows.map(\.id), ["A", "B"])
            XCTAssertEqual(result.randomID(excluding: "A"), "B")
            XCTAssertEqual(result.randomID(excluding: "B"), "A")
            let installed = LocalModelResults(rows, hardware: mac, layout: layout, download: .downloaded)
            XCTAssertEqual(installed.rows.map(\.id), ["A"])
            XCTAssertNil(installed.randomID(excluding: "A"))
            let empty = LocalModelResults(rows, hardware: mac, layout: layout, query: "Missing")
            XCTAssertTrue(empty.groups.isEmpty)
            XCTAssertNil(empty.randomID(excluding: nil))
        }
    }

    func testArchivedPinsStayInTheMainListIfInstalledOrRunning() throws {
        let rows = try [row("Archived", passed: 3, archived: true),
                        row("Installed", passed: 3, archived: true, installed: true),
                        row("Running", passed: 3, archived: true, running: true)]
        let list = LocalModelResults(rows, hardware: mac)
        XCTAssertEqual(list.groups.map(\.id), [.models])
        XCTAssertEqual(list.rows.map(\.id), ["Installed", "Running"])
        let archive = LocalModelResults(rows, hardware: mac, archive: true, download: .downloaded)
        XCTAssertEqual(archive.rows.map(\.id), ["Archived"])
    }

    func testExplicitSortBypassesPicksAndKeepsUnknownValuesLast() throws {
        let rows = try [row("Z", memory: 16, released: "2026-01-01", passed: 3),
                        row("A", memory: 24), row("B", memory: 8, released: "2026-02-01")]
        for direction in [SortOrder.forward, .reverse] {
            let sort = [LocalModelSort(column: .released, order: direction)]
            let saved = try JSONEncoder().encode(sort)
            let restored = try JSONDecoder().decode([LocalModelSort].self, from: saved)
            let list = LocalModelResults(rows, hardware: mac, sort: restored)
            XCTAssertEqual(list.groups.map(\.id), [.models])
            XCTAssertEqual(list.rows.map(\.id), direction == .forward ? ["Z", "B", "A"] : ["B", "Z", "A"])
        }
        for column in [LocalModelSort.Column.memory, .download] {
            let list = LocalModelResults(rows, hardware: mac, sort: [.init(column: column)])
            XCTAssertEqual(list.rows.map(\.id), ["B", "Z", "A"])
        }
    }

    func testTransferProgressDoesNotChangeRankOrFabricateUnknownTotals() throws {
        XCTAssertNil(LocalModelInstallState.checking.fraction)
        XCTAssertNil(LocalModelInstallState.downloading(downloaded: 7, total: 0).fraction)
        XCTAssertEqual(LocalModelInstallState.downloading(downloaded: 12, total: 10).fraction, 1)
        let first = try row("A", passed: 3)
        for bytes in [UInt64(1), 50, 99] {
            let second = try row("B", state: .downloading(downloaded: bytes, total: 100))
            let list = LocalModelResults([second, first], hardware: mac)
            XCTAssertEqual(list.rows.map(\.id), ["A", "B"])
            XCTAssertEqual(list.rows.last?.download?.fraction, Double(bytes) / 100)
            XCTAssertEqual(list.rows.last?.status, "Downloading")
        }
        XCTAssertEqual(try row("B", state: .failed("Offline")).status, "Failed")
        XCTAssertEqual(try row("B", installed: true, state: .installed).status, "Downloaded")
    }
}
