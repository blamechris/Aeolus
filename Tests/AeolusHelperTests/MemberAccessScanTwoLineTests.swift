import Foundation
import Testing

/// Which lines `MemberAccessScan` treats as members when a declaration is written in the
/// formatter's two-line spelling ([#605](https://github.com/blamechris/Aeolus/issues/605)): a
/// modifier alone on a line at four spaces, the declaration beneath it deeper.
///
/// `members(inSource:keyword:)`, `multipleBindings(inSource:)` and `accessorBlock(of:in:)` take
/// their answer from one function, `isMemberLine(at:in:)`, so these fixtures put all three
/// through it. `MemberAccessScanSpellingTests` holds the basic two-line fixture.
@Suite("MemberAccessScan reads the two-line modifier spelling, and only at member indent")
struct MemberAccessScanTwoLineTests {

    @Test("Whatever the declaration's indent, the run decides; a run that starts deeper is nested")
    func theRunsFirstLineDecidesWhetherADeepDeclarationIsAMember() {
        let fixture = """
            actor Probe {
                private
                        let deepProperty = 0

                @available(macOS 26.0, *)
                    nonisolated
                        func deepMethod() {
                    }

                struct Nested {
                    public
                        var inner = 0
                    var plain = 1
                }

                func body() {
                    let local = 0
                }
            }
            """
        let properties = MemberAccessScan.members(inSource: fixture, keyword: .property)
        let methods = MemberAccessScan.members(inSource: fixture, keyword: .method)

        #expect(
            properties.map(\.spelling) == ["private let deepProperty"],
            """
            the declaration is at twelve spaces, and the run above it starts at four, so it is \
            the member's. `inner`'s run starts at eight, a nested type's, and `local` has no run \
            above it. Found \(properties.map(\.spelling)).
            """
        )
        #expect(properties.map(\.isPrivate) == [true])
        #expect(
            methods.map(\.spelling) == [
                "@available(macOS 26.0, *) nonisolated func deepMethod()", "func body()",
            ])
    }

    @Test("Bindings and accessor blocks are read in the two-line spelling, as members are")
    func theTwoLineSpellingIsReadByBindingsAndAccessorBlocks() throws {
        let fixture = """
            actor Probe {
                private
                    var first = 0, second = 1

                nonisolated(unsafe)
                    var view: Int {
                        get { 0 }
                        set { _ = newValue }
                    }

                struct Nested {
                    public
                        var inner = 0, other = 1
                }
            }
            """

        #expect(
            MemberAccessScan.multipleBindings(inSource: fixture) == ["var first = 0, second = 1"],
            """
            `multipleBindings` has to agree with `members(inSource:keyword:)` on which lines are \
            members: the eight-space declaration under a four-space modifier is one, and the one \
            in the nested type is not.
            """
        )
        let block = try MemberAccessScan.accessorBlock(of: "view", in: fixture)
        #expect(
            block?.contains("set { _ = newValue }") == true,
            "`accessorBlock` finds a `var` in the two-line spelling. Found \(block ?? "nil").")
        #expect(try MemberAccessScan.accessorBlock(of: "inner", in: fixture) == nil)
    }
}
