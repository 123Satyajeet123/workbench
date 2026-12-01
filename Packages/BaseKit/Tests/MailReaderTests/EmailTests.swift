import Foundation
import Testing

@testable import MailReader

private func parse(_ text: String) -> Email { Email(raw: Data(text.utf8)) }

struct EmailTests {
    @Test func aPlainMessageGivesItsSenderSubjectDateAndText() throws {
        let mail = parse(
            """
            From: "Asha Rao" <asha@acme.example>\r
            To: Kabir <kabir@hizen.example>, raj@hizen.example\r
            Cc: =?UTF-8?B?TWVlcmEgS8OkcHVy?= <meera@hizen.example>\r
            Subject: Re: Login API\r
            Date: Wed, 25 Nov 2026 10:15:00 +0530\r
            Message-ID: <abc@acme.example>\r
            \r
            The login API ships tonight.\r
            Kabir, can you send the signing key?\r
            """)
        #expect(mail.from == EmailAddress(name: "Asha Rao", address: "asha@acme.example"))
        #expect(mail.to.map(\.address) == ["kabir@hizen.example", "raj@hizen.example"])
        #expect(mail.cc.first?.name == "Meera Käpur")
        #expect(mail.subject == "Re: Login API" && mail.messageID == "<abc@acme.example>")
        let date = try #require(mail.date)
        #expect(date == ISO8601DateFormatter().date(from: "2026-11-25T04:45:00Z"))
        #expect(mail.text == "The login API ships tonight.\nKabir, can you send the signing key?")
        #expect(!mail.isBulk)
    }

    @Test func aMultipartMessagePrefersPlainTextAndDecodesQuotedPrintableAndBase64() {
        let mail = parse(
            """
            From: raj@hizen.example\r
            Subject: =?iso-8859-1?Q?Caf=E9_plan?=\r
            Content-Type: multipart/mixed; boundary="outer"\r
            \r
            --outer\r
            Content-Type: multipart/alternative; boundary=inner\r
            \r
            --inner\r
            Content-Type: text/plain; charset=utf-8\r
            Content-Transfer-Encoding: quoted-printable\r
            \r
            Pay the vendor in r=C3=BApees, not d=\r
            ollars.\r
            --inner\r
            Content-Type: text/html\r
            \r
            <p>ignored</p>\r
            --inner--\r
            --outer\r
            Content-Type: application/pdf\r
            Content-Disposition: attachment; filename="deck.pdf"\r
            Content-Transfer-Encoding: base64\r
            \r
            JVBERi0=\r
            --outer--\r
            """)
        #expect(mail.subject == "Café plan")
        #expect(mail.text == "Pay the vendor in rúpees, not dollars.")
        #expect(mail.attachments == ["deck.pdf"])
    }

    @Test func htmlOnlyMailBecomesTextAndBase64BodiesDecode() {
        let html = Data(
            "<html><style>p{}</style><body><p>Meet at <b>4pm</b> &amp; bring the deck</p><br>Thanks</body></html>".utf8
        )
        .base64EncodedString()
        let mail = parse(
            """
            From: ana@acme.example\r
            Content-Type: text/html; charset="UTF-8"\r
            Content-Transfer-Encoding: base64\r
            \r
            \(html)\r
            """)
        #expect(mail.text == "Meet at 4pm & bring the deck\nThanks")
    }

    @Test func quotedRepliesAndSignaturesAreLeftOut() {
        let mail = parse(
            """
            From: ana@acme.example\r
            \r
            Sounds good, Friday it is.\r
            \r
            -- \r
            Ana Rao, CEO\r
            \r
            On Tue, 24 Nov 2026 at 18:00, Kabir <kabir@hizen.example> wrote:\r
            > Can we move the call to Friday?\r
            """)
        #expect(mail.text == "Sounds good, Friday it is.")
    }

    @Test func listsNewslettersAndRobotsAreBulk() {
        for header in [
            "List-Unsubscribe: <mailto:u@news.example>", "Precedence: bulk", "Auto-Submitted: auto-generated",
            "List-Id: <team.lists.example>",
        ] {
            #expect(parse("From: news@shop.example\r\n\(header)\r\n\r\nSale").isBulk, "\(header)")
        }
        #expect(parse("From: GitHub <noreply@github.example>\r\n\r\nPR merged").isBulk)
        #expect(!parse("From: ana@acme.example\r\nAuto-Submitted: no\r\n\r\nHi").isBulk)
    }

    @Test func aMessageCutShortStillReads() {
        let mail = parse(
            "From: ana@acme.example\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\nContent-Type: text/plain\r\n\r\nHalf a messa"
        )
        #expect(mail.text == "Half a messa")
    }
}
