import Testing
@testable import DesignSystem

@Suite("Figures to clean")
struct FormatsTests {
    @Test func underOneMegabyteReadsClean() {
        #expect(Formats.sizeOrClean(0) == "Clean")
        #expect(Formats.sizeOrClean(999_999) == "Clean")
        #expect(Formats.sizeOrClean(1_000_000) != "Clean")
        #expect(Formats.sizePartsOrClean(12_000).value == "Clean")
        #expect(Formats.sizePartsOrClean(12_000).unit.isEmpty)
        #expect(Formats.sizePartsOrClean(5_000_000_000).unit == "GB")
    }
}
