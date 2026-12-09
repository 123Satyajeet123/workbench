import Foundation
import Testing

@testable import WorkbenchCore

private let line = Evidence(
    id: 1, start: t0, line: "[Brave] Himanshu Negi: ask arnav about strapi", quotable: ["ask arnav about strapi"])

private let members = [
    "Himanshu Negi", "Arnav Brave", "Yuthika Rao", "Kiran Rao", "︻┳デ═—", "+1 (201) 975‑1250", "Shivansh (You)",
]

@Suite struct MemberTrimTests {
    @Test func onlyMembersInTheLinesOrKeptAreSent() {
        let set = EvidenceSet(
            lines: [line], context: ["members": members, "founder": ["Shivansh (You)"], "topics": ["Strapi"]])
        let trimmed = set.keepingMembers(of: "members", alsoKeeping: ["Yuthika Rao"])
        #expect(trimmed.context["members"] == ["Himanshu Negi", "Arnav Brave", "Yuthika Rao", "Shivansh (You)"])
        #expect(trimmed.context["topics"] == ["Strapi"] && trimmed.lines == [line])
    }

    @Test func aSymbolNameIsKeptOnlyWhenItAppearsVerbatim() {
        let set = EvidenceSet(
            lines: [Evidence(id: 1, start: t0, line: "[Den] ︻┳デ═—: selling a GPU", quotable: ["selling a GPU"])],
            context: ["members": ["︻┳デ═—", ":3", "+1 (201) 975‑1250"], "founder": []])
        #expect(set.keepingMembers(of: "members", alsoKeeping: []).context["members"] == ["︻┳デ═—"])
    }

    @Test func aNonLatinNameIsKeptWhenItsWordIsInTheLines() {
        let set = EvidenceSet(
            lines: [Evidence(id: 1, start: t0, line: "राहुल: कल deploy", quotable: ["कल deploy"])],
            context: ["members": ["राहुल शर्मा", "अमित"]])
        #expect(set.keepingMembers(of: "members", alsoKeeping: []).context["members"] == ["राहुल शर्मा"])
    }

    @Test func theReaderSendsAndChecksOnlyTheTrimmedMembers() async throws {
        let item = { (person: String) in
            #"{"person":"\#(person)","project":"Strapi","kind":"plan","text":"Ask Arnav","eta":"","at":"","asks":"fyi","stance":"said","cite":1,"quote":"ask arnav about strapi"}"#
        }
        let model = ScriptedModel(#"{"items":[\#(item("Yuthika Rao")),\#(item("Himanshu Negi"))],"closes":[]}"#)
        let result = try await HelperReader(spec: .team, model: RecordedModel(model, store: try makeStore())).read(
            day: WorkDay(containing: t0), scope: "team",
            evidence: EvidenceSet(
                lines: [line], context: ["members": members, "founder": ["Shivansh (You)"]]))
        let input = try #require(model.inputs.withLock { $0 }.first)
        #expect(input.contains("Members: Himanshu Negi, Arnav Brave, Shivansh (You)"))
        #expect(!input.contains("Yuthika") && !input.contains("︻┳デ═—"))
        #expect(result.items.map { $0["person"] } == ["Himanshu Negi"])
    }
}
