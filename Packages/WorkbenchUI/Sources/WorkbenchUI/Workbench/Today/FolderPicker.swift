import SwiftUI

struct FolderPicker: View {
    @Binding var shown: String
    @Environment(TodayModel.self) private var today

    var body: some View {
        if !today.scopes.isEmpty {
            Picker("Folder", selection: Binding(get: { today.scope(shown) == nil ? "" : shown }, set: { shown = $0 })) {
                Text("All").tag("")
                ForEach(today.scopes) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }
}

struct FolderHeading: View {
    let scope: TodayScope

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Label(scope.name, systemImage: scope.id == FolderKey.unsorted ? "tray" : "folder")
                .textStyle(.title, weight: .bold)
            if scope.isPaused { Text("Paused").foregroundStyle(.supporting) }
        }
    }
}
