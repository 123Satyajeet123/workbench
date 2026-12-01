import Foundation
import Testing

@testable import WorkbenchCore

@Suite struct MailSpecTests {
    @Test func theMailMachineKeepsPipsFactsReadsEmailAndNudgesNobody() {
        let mail = HelperSpec.teamMail
        #expect(mail.source == .imapMail && mail.source.kind == .mail && mail.source.lineNoun == "emails")
        #expect(mail.task != HelperSpec.team.task && mail.task != HelperSpec.teamTelegram.task)
        #expect(mail.fields == HelperSpec.team.fields && mail.lifecycle == HelperSpec.team.lifecycle)
        #expect(mail.nudge == nil, "nobody is expected to write every day")
        #expect(mail.brief.contains("email") && !mail.brief.contains("chats"))
        #expect(mail.source.lines.contains("email") && mail.update(toward: .teamMail) == nil)
    }
}
