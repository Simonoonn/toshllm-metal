import XCTest

/// The interface is Chinese: every string the app can show must have a `zh.json`
/// entry, or it falls back to the English key and the UI goes half-and-half
/// (that is exactly what " · recommended" and "Use settings" looked like).
final class LocalizationCoverageTests: XCTestCase {
    private func langDirectory() -> URL {
        // Tests/ToshLLMTests/<this file> → repo root → Assets/lang
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Assets/lang")
    }

    func testEveryTemplateKeyIsTranslatedToChinese() throws {
        let dir = langDirectory()
        let template = try JSONDecoder().decode([String: String].self,
                                                from: Data(contentsOf: dir.appendingPathComponent("_template.json")))
        let zh = try JSONDecoder().decode([String: String].self,
                                          from: Data(contentsOf: dir.appendingPathComponent("zh.json")))
        let missing = template.keys.filter { zh[$0] == nil }.sorted()
        XCTAssertTrue(missing.isEmpty, "Sin traducción al chino: \(missing.prefix(20))")
        let empty = zh.filter { $0.value.trimmingCharacters(in: .whitespaces).isEmpty }.keys.sorted()
        XCTAssertTrue(empty.isEmpty, "Traducciones vacías: \(empty.prefix(20))")
    }
}
