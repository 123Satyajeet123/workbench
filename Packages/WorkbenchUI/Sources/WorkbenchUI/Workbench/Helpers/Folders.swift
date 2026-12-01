import Foundation
import LocalSources
import WorkbenchCore

struct Folder: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var name: String
    var isPaused = false
    var ownsTelegram = false
    var readsWhatsAppBusiness = false
    var gitlabHost: String?
    var gitlabUser: String?

    init(id: String, name: String, isPaused: Bool = false) {
        self.id = id
        self.name = name
        self.isPaused = isPaused
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        isPaused = try values.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        ownsTelegram = try values.decodeIfPresent(Bool.self, forKey: .ownsTelegram) ?? false
        readsWhatsAppBusiness = try values.decodeIfPresent(Bool.self, forKey: .readsWhatsAppBusiness) ?? false
        gitlabHost = try values.decodeIfPresent(String.self, forKey: .gitlabHost)
        gitlabUser = try values.decodeIfPresent(String.self, forKey: .gitlabUser)
    }

    var whatsAppContainer: URL {
        readsWhatsAppBusiness ? WhatsAppChatReader.businessContainer : WhatsAppChatReader.defaultContainer
    }
}

enum FolderKey {
    static let all = StateKey<[Folder]>.json("folders")
    static let shown = "today.folder"
    static let unsorted = "unsorted"
}
