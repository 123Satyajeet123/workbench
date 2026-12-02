import Foundation
import GRDB

public struct ItemEdit: Equatable, Sendable {
    public var text: String
    public var due: WorkDay?
    public var at: String?

    public init(text: String, due: WorkDay?, at: String?) {
        self.text = text
        self.due = due
        self.at = at
    }
}

extension Item {
    static let editedField = "edited"

    public var editedFields: Set<String> {
        Set(self[Self.editedField].split(separator: ",").map(String.init))
    }

    public var asSaid: Item {
        guard !editedFields.isEmpty || fields.keys.contains(where: { $0.hasPrefix("was.") }) else { return self }
        var item = self
        for field in editedFields { item.fields[field] = fields["was.\(field)"] ?? "" }
        item.fields = item.fields.filter { $0.key != Self.editedField && !$0.key.hasPrefix("was.") }
        return item
    }
}

extension Store {
    public func edit(item id: Int64, to edit: ItemEdit) throws {
        try writer.write { db in
            guard let text = try String.fetchOne(db, sql: "SELECT fields FROM item WHERE id = ?", arguments: [id])
            else { return }
            var fields = try JSONDecoder().decode([String: String].self, from: Data(text.utf8))
            let wanted = ["text": edit.text.cleaned, "eta": edit.due?.description, "at": edit.at]
            var edited = Set(fields[Item.editedField]?.split(separator: ",").map(String.init) ?? [])
            for (field, value) in wanted.sorted(by: { $0.key < $1.key }) where fields[field]?.cleaned != value {
                if fields["was.\(field)"] == nil { fields["was.\(field)"] = fields[field] ?? "" }
                fields[field] = value
                edited.insert(field)
            }
            guard !edited.isEmpty else { return }
            fields[Item.editedField] = edited.sorted().joined(separator: ",")
            try db.execute(sql: "UPDATE item SET fields = ? WHERE id = ?", arguments: [try Coding.json(fields), id])
        }
    }
}
