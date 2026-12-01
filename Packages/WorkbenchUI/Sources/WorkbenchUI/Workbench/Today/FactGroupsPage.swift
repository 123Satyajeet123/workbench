import SwiftUI
import WorkbenchCore

struct FactGroupsPage: View {
    enum Lens {
        case people, projects

        var title: String { self == .people ? "People" : "Projects" }
        var empty: String {
            self == .people
                ? "No facts about people in the last 7 days." : "No facts about projects in the last 7 days."
        }
    }

    let lens: Lens
    @Environment(TodayModel.self) private var model
    @AppStorage(FolderKey.shown) private var shown = ""

    var body: some View {
        Page(
            intro: lens == .people ? .people : .projects, title: lens.title,
            subtitle: "The last \(TodayModel.days) days, open first"
        ) {
            FolderPicker(shown: $shown)
            FactGroupsBody(sections: sections, model: model)
        }
        .onAppear(perform: model.refresh)
    }

    private var sections: [FactGroupsBody.Section] {
        if model.scopes.isEmpty { return [section(model.all, titled: false)] }
        if !shown.isEmpty, let scope = model.scope(shown) { return [section(scope, titled: false)] }
        return model.scopes.map { section($0, titled: true) }
    }

    private func section(_ scope: TodayScope, titled: Bool) -> FactGroupsBody.Section {
        FactGroupsBody.Section(
            scope: titled ? scope : nil, groups: lens == .people ? scope.people : scope.projectGroups,
            empty: titled ? "Nothing in \(scope.name) yet." : lens.empty)
    }
}

struct FactGroupsBody: View {
    struct Section: Identifiable {
        var scope: TodayScope?
        var groups: [FactGroup]
        var empty: String

        var id: String { scope?.id ?? "" }
    }

    let sections: [Section]
    let model: TodayModel
    @Namespace private var lines
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(sections: [Section], model: TodayModel) {
        self.sections = sections
        self.model = model
    }

    init(groups: [FactGroup], empty: String, model: TodayModel) {
        self.init(sections: [Section(groups: groups, empty: empty)], model: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            ProblemSlotBanner(slot: model.problems)
            if let undo = model.undoable { UndoBar(undo: undo, model: model) }
            ForEach(sections) { section in
                if let scope = section.scope { FolderHeading(scope: scope).padding(.top, Space.s) }
                if section.groups.isEmpty { Text(section.empty).foregroundStyle(.supporting) }
                ForEach(section.groups) { group in
                    TodaySection(group.name, count: group.open.isEmpty ? nil : group.open.count) {
                        ForEach(group.open) { line($0) }
                        if !group.rest.isEmpty {
                            Fold("Earlier · \(group.rest.count)") {
                                ForEach(group.rest) { line($0) }
                            }
                            .foregroundStyle(.supporting)
                        }
                    }
                }
            }
        }
        .animation(Motion.settle(reduceMotion: reduceMotion), value: model.revision)
    }

    private func line(_ item: Item) -> some View {
        FactLine(item: item, model: model)
            .matchedGeometryEffect(id: item.id, in: lines)
    }
}
