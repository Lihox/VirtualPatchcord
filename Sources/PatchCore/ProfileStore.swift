import Foundation

public struct ProfileStore {
    public let url: URL

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VirtualPatchcord/profiles.json")
    }

    public init(url: URL = ProfileStore.defaultURL) { self.url = url }

    /// Нет файла или он повреждён — стартовые профили.
    public func load() -> [Profile] {
        guard let d = try? Data(contentsOf: url), let p = try? JSONDecoder().decode([Profile].self, from: d), !p.isEmpty
        else { return Profile.presets }
        return p
    }

    public func save(_ profiles: [Profile]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(profiles).write(to: url, options: .atomic)
    }

    public static func export(_ p: Profile, to url: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(p).write(to: url, options: .atomic)
    }

    /// Импорт выдаёт новые id и отбрасывает профиль с недопустимым числом адаптеров.
    public static func importProfile(from url: URL) throws -> Profile {
        let p = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: url))
        guard (Profile.minAdapters...Profile.maxAdapters).contains(p.adapters.count) else {
            throw EngineError(description: "В профиле должно быть от 2 до 5 адаптеров")
        }
        return p.copy(named: p.name)
    }
}
