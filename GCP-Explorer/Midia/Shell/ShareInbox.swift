import Foundation

/// Caixa de entrada entre a extensão "Compartilhar" e o app, numa pasta de App Group.
/// O SideStore renomeia o grupo com o código da equipe: o nome real vem do perfil embutido.
enum ShareInbox {
    static let group = "group.br.com.gestaoculturalpro.explorer"
    static let linkFile = "link.gcplink"

    static var root: URL? {
        for id in profileGroups() + [group] {
            if let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) { return u.appendingPathComponent("Entrada", isDirectory: true) }
        }
        return nil
    }
    private static func profileGroups() -> [String] {
        guard let u = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let d = try? Data(contentsOf: u),
              let a = d.range(of: Data("<?xml".utf8)), let b = d.range(of: Data("</plist>".utf8), in: a.lowerBound..<d.endIndex),
              let p = try? PropertyListSerialization.propertyList(from: d[a.lowerBound..<b.upperBound], format: nil) as? [String: Any],
              let e = p["Entitlements"] as? [String: Any], let g = e["com.apple.security.application-groups"] as? [String] else { return [] }
        return g.sorted { $0.hasPrefix(group) && !$1.hasPrefix(group) }
    }

    /// Pasta em montagem: só aparece para o app depois de `seal`.
    static func open() throws -> URL? {
        guard let root else { return nil }
        let dir = root.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static func seal(_ dir: URL) throws {
        let name = String(format: "%012.0f-", Date().timeIntervalSince1970 * 100) + dir.lastPathComponent.dropFirst()
        try FileManager.default.moveItem(at: dir, to: dir.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true))
    }
    /// Entregas prontas, da mais antiga para a mais nova; as abandonadas há mais de um dia são apagadas.
    static func pending() -> [URL] {
        guard let root, let all = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) else { return [] }
        for d in all where d.lastPathComponent.hasPrefix(".") {
            if let t = (try? d.resourceValues(forKeys: [.creationDateKey]))?.creationDate, t < Date(timeIntervalSinceNow: -86400) { try? FileManager.default.removeItem(at: d) }
        }
        return all.filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
