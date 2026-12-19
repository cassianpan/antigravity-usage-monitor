import Foundation
import XCTest
@testable import UsageCore

final class PricingCatalogParityTests: XCTestCase {
    private struct SharedPricingCatalog: Decodable {
        struct ParityCase: Decodable {
            let model: String
            let at: String
            let unpriced: Bool?
            let input: Double?
            let cacheRead: Double?
            let output: Double?
            let longContextThreshold: Int?
            let longInput: Double?
            let longCacheRead: Double?
            let longOutput: Double?
        }

        let version: Int
        let modelEnums: [String: String]
        let parityCases: [ParityCase]
    }

    private func sharedCatalogURL() -> URL {
        let fromFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("shared/pricing-catalog.json", isDirectory: false)
        if FileManager.default.fileExists(atPath: fromFile.path) {
            return fromFile
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("shared/pricing-catalog.json", isDirectory: false)
    }

    func testSwiftPricingCatalogMatchesSharedJSONParityCases() throws {
        let catalogURL = sharedCatalogURL()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: catalogURL.path),
            "shared/pricing-catalog.json must exist at \(catalogURL.path)"
        )

        let raw = try Data(contentsOf: catalogURL)
        XCTAssertEqual(
            EmbeddedPricingCatalog.rawJSONData,
            raw,
            "EmbeddedPricingCatalog.swift must stay byte-identical to shared/pricing-catalog.json"
        )
        let shared = try JSONDecoder().decode(SharedPricingCatalog.self, from: raw)
        XCTAssertEqual(shared.version, 1)
        XCTAssertGreaterThanOrEqual(shared.parityCases.count, 25, "Expected full parity matrix in shared/pricing-catalog.json")

        var sharedEnums: [Int: String] = [:]
        for (k, v) in shared.modelEnums {
            if let intKey = Int(k) {
                sharedEnums[intKey] = v
            }
        }
        XCTAssertEqual(
            ConversationTelemetryReader.knownModelEnums,
            sharedEnums,
            "Swift ConversationTelemetryReader.knownModelEnums must match shared/pricing-catalog.json modelEnums"
        )

        let catalog = PricingCatalog.default

        for (index, item) in shared.parityCases.enumerated() {
            let date = try XCTUnwrap(
                ISO8601DateParser.parse(item.at),
                "Case #\(index) (\(item.model)): invalid ISO8601 timestamp \(item.at)"
            )
            let actual = catalog.price(for: item.model, at: date)

            if item.unpriced == true {
                XCTAssertNil(actual, "Case #\(index) (\(item.model) @ \(item.at)) must be unpriced")
                continue
            }

            let price = try XCTUnwrap(
                actual,
                "Case #\(index) (\(item.model) @ \(item.at)) returned nil instead of expected price"
            )
            let expectedInput = try XCTUnwrap(item.input, "Case #\(index) missing expected input rate")
            let expectedCacheRead = try XCTUnwrap(item.cacheRead, "Case #\(index) missing expected cacheRead rate")
            let expectedOutput = try XCTUnwrap(item.output, "Case #\(index) missing expected output rate")

            XCTAssertEqual(
                price.inputPerMillion,
                expectedInput,
                accuracy: 1e-9,
                "Case #\(index) (\(item.model) @ \(item.at)) inputPerMillion mismatch"
            )
            XCTAssertEqual(
                price.cacheReadPerMillion,
                expectedCacheRead,
                accuracy: 1e-9,
                "Case #\(index) (\(item.model) @ \(item.at)) cacheReadPerMillion mismatch"
            )
            XCTAssertEqual(
                price.outputPerMillion,
                expectedOutput,
                accuracy: 1e-9,
                "Case #\(index) (\(item.model) @ \(item.at)) outputPerMillion mismatch"
            )
            XCTAssertEqual(
                price.longContextThreshold,
                item.longContextThreshold,
                "Case #\(index) (\(item.model) @ \(item.at)) longContextThreshold mismatch"
            )

            if item.longContextThreshold != nil {
                let expectedLongInput = try XCTUnwrap(item.longInput, "Case #\(index) missing longInput")
                let expectedLongCacheRead = try XCTUnwrap(item.longCacheRead, "Case #\(index) missing longCacheRead")
                let expectedLongOutput = try XCTUnwrap(item.longOutput, "Case #\(index) missing longOutput")

                XCTAssertEqual(
                    price.longInputPerMillion ?? -1,
                    expectedLongInput,
                    accuracy: 1e-9,
                    "Case #\(index) (\(item.model)) longInputPerMillion mismatch"
                )
                XCTAssertEqual(
                    price.longCacheReadPerMillion ?? -1,
                    expectedLongCacheRead,
                    accuracy: 1e-9,
                    "Case #\(index) (\(item.model)) longCacheReadPerMillion mismatch"
                )
                XCTAssertEqual(
                    price.longOutputPerMillion ?? -1,
                    expectedLongOutput,
                    accuracy: 1e-9,
                    "Case #\(index) (\(item.model)) longOutputPerMillion mismatch"
                )
            } else {
                XCTAssertNil(price.longInputPerMillion, "Case #\(index) (\(item.model)) unexpected longInputPerMillion")
                XCTAssertNil(price.longCacheReadPerMillion, "Case #\(index) (\(item.model)) unexpected longCacheReadPerMillion")
                XCTAssertNil(price.longOutputPerMillion, "Case #\(index) (\(item.model)) unexpected longOutputPerMillion")
            }
        }
    }
}
