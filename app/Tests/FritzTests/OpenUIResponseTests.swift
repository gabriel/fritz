import XCTest
@testable import FritzApp

final class OpenUIResponseTests: XCTestCase {
    func testFencedInterfaceResolvesForwardReferencesAsStatementsArrive() throws {
        let prefix = #"""
            Compare the totals.

            ```openui-lang
            root = Stack([heading, next])
            heading = Heading("Hours \u2605")
            """# + "\n"
        let first = try interface(in: prefix + #"next = Button("Explain", @ToAssistant("More"#, streaming: true)
        guard case .stack(let firstChildren) = first else { return XCTFail("Expected a layout while streaming") }
        XCTAssertEqual(firstChildren.count, 1)
        guard case .heading(let text) = firstChildren.first?.component else { return XCTFail("Expected a heading") }
        XCTAssertEqual(text, "Hours ★")

        let done = prefix + #"""
            next = Button("Explain", @ToAssistant("More detail, please."))
            ```

            The totals are estimates.
            """#
        let final = try interface(in: done)
        guard case .stack(let children) = final, children.count == 2,
              case .button(let button) = children[1].component,
              case .followUp(let followUp) = button.action else { return XCTFail("Expected a follow-up button") }
        XCTAssertEqual(followUp, "More detail, please.")
        let prose = OpenUIResponse.sections(in: done, isStreaming: false).compactMap { section -> String? in
            guard case .markdown(let text) = section else { return nil }
            return String(text)
        }
        XCTAssertEqual(prose, ["Compare the totals.\n\n", "\nThe totals are estimates."])
    }

    func testOrdinaryCodeContainingAnOpenUIFenceStaysMarkdown() {
        let example = """
            ````markdown
            ```openui-lang
            root = Stack([Heading("Example")])
            ```
            ````
            """
        let sections = OpenUIResponse.sections(in: example, isStreaming: false)
        guard sections.count == 1, case .markdown(let markdown) = sections.first else {
            return XCTFail("Expected an ordinary code example")
        }
        XCTAssertEqual(markdown, example[...])
    }

    func testBadChildrenDoNotReplaceValidSiblingsOrCreateActions() throws {
        let response = """
            ```openui-lang
            root = Stack([loop, invalidLink, mutation, status])
            loop = Stack([loop])
            invalidLink = Button("Open", @OpenUrl("file:///private/tmp/demo"))
            mutation = Mutation("save", {})
            status = TextContent("Earlier result")
            status = TextContent("Latest result")
            ```
            """
        let root = try interface(in: response)
        guard case .stack(let children) = root, children.count == 1,
              case .text(let status) = children.first?.component else { return XCTFail("Expected only the status") }
        XCTAssertEqual(status, "Latest result")
    }

    func testFormRecoversTheSubmitButtonGeneratedInsideItsFields() throws {
        let response = """
            ```openui-lang
            root = Stack([table, form])
            table = Table(["Plan", "Price/Month"], [["Basic", "$10"], ["Plus", "$20"], ["Pro", "$40"]])
            form = Form("Help me choose", [planField, submitButton], @ToAssistant("Which plan do you recommend for my needs?"))
            planField = Field("Plan preference:")

            submitButton = Button("Submit", @ToAssistant("Please recommend the best plan for my needs based on this table."))
            ```
            """
        let root = try interface(in: response)
        guard case .stack(let children) = root, children.count == 2,
              case .table = children[0].component,
              case .form(let title, let fields, let button) = children[1].component,
              case .followUp(let followUp) = button.action else {
            return XCTFail("Expected both the comparison and the interactive form")
        }
        XCTAssertEqual(title, "Help me choose")
        XCTAssertEqual(fields.map(\.label), ["Plan preference:"])
        XCTAssertEqual(button.label, "Submit")
        XCTAssertEqual(followUp, "Please recommend the best plan for my needs based on this table.")
    }

    private func interface(in response: String, streaming: Bool = false) throws -> OpenUIComponent {
        let rendererInput = OpenUIResponse.sections(in: response, isStreaming: streaming).compactMap { section -> OpenUIComponent? in
            guard case .interface(_, let program, _) = section else { return nil }
            return program.root().flatMap(OpenUIComponent.init)
        }
        return try XCTUnwrap(rendererInput.first)
    }
}
