import Foundation
import Testing
import WorkbenchCore

@testable import WorkbenchUI

@Suite struct QuickAddTests {
    @Test func aTaskGoesIntoTheShownFolderAndNowhereForAllOrNotInAFolder() {
        let scopes: Set<String> = ["f1", FolderKey.unsorted]
        #expect(QuickAdd.folder(for: "f1", among: scopes) == "f1")
        #expect(QuickAdd.folder(for: "", among: scopes) == nil)
        #expect(QuickAdd.folder(for: FolderKey.unsorted, among: scopes) == nil)
        #expect(QuickAdd.folder(for: "deleted", among: scopes) == nil)
    }

    @Test func aDatePickedAtTwoInTheMorningStaysOnThatDay() throws {
        let twoAM = try #require(Calendar.current.date(bySettingHour: 2, minute: 0, second: 0, of: Date()))
        let picked = WorkDay(containing: TaskEditSheet.noon(of: twoAM))
        #expect(
            picked.description
                == WorkDay(containing: Calendar.current.startOfDay(for: twoAM).addingTimeInterval(43_200)).description)
        #expect(picked != WorkDay(containing: twoAM))
    }
}
