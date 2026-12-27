import Foundation
import ObjectiveC

/// As telas usam o texto em português como chave; en/es vêm de Resources/*.lproj,
/// gerados dos dicionários do Android por Tools/gen-strings.mjs.
enum AppLanguage {
    static let options: [(id: String, name: String)] = [("auto", "Sistema"), ("pt", "Português"), ("en", "English"), ("es", "Español")]
    static var chosen: String {
        get { UserDefaults.standard.string(forKey: "lang") ?? "auto" }
        set { UserDefaults.standard.set(newValue, forKey: "lang"); apply() }
    }
    static var code: String {
        if chosen != "auto" { return chosen }
        for l in Locale.preferredLanguages {
            let c = String(l.prefix(2)).lowercased()
            if ["pt", "en", "es"].contains(c) { return c }
        }
        return "en"
    }
    static var locale: Locale { Locale(identifier: ["pt": "pt_BR", "en": "en_US", "es": "es_ES"][code] ?? "pt_BR") }
    fileprivate static var bundle: Bundle?

    static func apply() {
        object_setClass(Bundle.main, LanguageBundle.self)
        bundle = Bundle.main.path(forResource: code == "pt" ? "pt-BR" : code, ofType: "lproj").flatMap { Bundle(path: $0) }
    }
}

private final class LanguageBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table: String?) -> String {
        guard let b = AppLanguage.bundle else { return super.localizedString(forKey: key, value: value, table: table) }
        return b.localizedString(forKey: key, value: value, table: table)
    }
}

/// Traduz uma String (fora de Text literal). `args` preenchem {0}, {1}…
func L(_ key: String, _ args: CVarArg...) -> String {
    var s = Bundle.main.localizedString(forKey: key, value: key, table: nil)
    if let n = args.first as? Int, n == 1, key.hasPrefix("{0} itens") {
        for (many, one) in [("itens retirados", "item retirado"), ("itens importados", "item importado"), ("itens selecionados", "item selecionado"), ("itens", "item"),
                            ("elementos retirados", "elemento retirado"), ("elementos importados", "elemento importado"), ("elementos seleccionados", "elemento seleccionado"), ("elementos", "elemento"), ("items", "item")] where s.contains(many) {
            s = s.replacingOccurrences(of: many, with: one); break
        }
    }
    for (i, a) in args.enumerated() { s = s.replacingOccurrences(of: "{\(i)}", with: "\(a)") }
    return s
}
