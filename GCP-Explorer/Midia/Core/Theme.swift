import SwiftUI

/// Paletas do Android (src/js/themes.js), claras e escuras.
struct Palette: Equatable {
    var background, panel, deep, surface, text, dim, bright, accent, selection: Color
    init(_ v: String) {
        let c = v.split(separator: " ").map { Color(hex: UInt32($0, radix: 16) ?? 0) }
        background = c[0]; panel = c[1]; deep = c[2]; surface = c[3]; text = c[4]
        dim = c[5]; bright = c[6]; accent = c[7]; selection = c[8]
    }
}

struct AppTheme: Identifiable {
    let id: String, name: String, dark: Palette, light: Palette
    init(_ id: String, _ name: String, _ dark: String, _ light: String) {
        self.id = id; self.name = name; self.dark = Palette(dark); self.light = Palette(light)
    }
    static let all: [AppTheme] = [
        AppTheme("prisma", "Prisma", "0f1220 0b0e19 080a12 181c2e e6e8f2 8d93ad ffffff 8b9cff 2a3160", "f6f7fb eceef6 e2e5f0 ffffff 1b1f33 5c6280 0a0d1a 4f5ee8 d8dcfb"),
        AppTheme("obsidian", "Obsidiana", "121212 0c0c0c 070707 1c1c1c e8e6e3 8f8b85 ffffff e8c07d 3a3226", "faf9f7 f1efeb e7e4de ffffff 1d1b18 6b665e 000000 a87422 efe2c8"),
        AppTheme("ocean", "Oceano", "0d1b2a 0a1622 07111a 14263a dbe7f3 8aa2bb f4f9ff 5fb3f9 1d3d5e", "f2f7fc e6eff8 d9e6f3 ffffff 11243a 557089 06111e 1673c9 cfe4f8"),
        AppTheme("emerald", "Esmeralda", "0e1714 0a120f 070d0b 15221d dcefe6 86a597 f3fffa 4fd69c 1c3d30", "f3faf6 e7f3ec daebe1 ffffff 11261c 53705f 04140c 13925b cdeedd"),
        AppTheme("amethyst", "Ametista", "151021 100c1a 0b0812 1e172f ebe3f7 9a8db3 ffffff b98cff 382a5c", "f8f5fd efe9f9 e5dcf5 ffffff 20163a 66598a 0e0820 7b3fe4 e4d6fb"),
        AppTheme("amber", "Âmbar", "17130c 110e08 0b0905 211b11 f1e7d4 a8977a fffaf0 f5a524 41321a", "fcf8f0 f5eedf ece2cc ffffff 2a2010 76664a 140e03 c27803 f6e3bd"),
        AppTheme("ruby", "Rubi", "1a0f12 140b0e 0d0709 25151a f3e1e5 a8868e fff5f7 ff5d7a 4a1d29", "fdf5f6 f8eaed f1dce1 ffffff 2e1218 7d5660 16050a d11f45 f8d3db"),
        AppTheme("arctic", "Ártico", "11161c 0d1116 090c10 18202a e3ebf2 8b9aab ffffff 88c0d0 253545", "f5f8fa eaf0f4 dfe7ee ffffff 16212c 5b6b7b 071018 2e7d97 d3e6ee"),
        AppTheme("sakura", "Sakura", "1b1218 150e13 0f0a0d 261a22 f4e4ee ad8fa1 fff7fc ff8fc8 4b2a3e", "fdf6fa f9ebf3 f3dfea ffffff 341a2a 80607a 190a13 d6409f f9d6ea"),
        AppTheme("coffee", "Café", "1a1512 14100e 0e0b09 241d19 efe5dc a39283 fffaf5 d4a373 43352a", "faf6f2 f2ebe3 e8ded3 ffffff 2b2018 77685b 150e09 94643a eddccb"),
        AppTheme("neon", "Neon", "0a0a12 07070d 040408 12121f e4e6ff 8486aa ffffff 00f0ff 1d2147", "f7f7ff ececfa e0e0f4 ffffff 141430 5a5c85 05051a 0077ff d6e4ff"),
        AppTheme("forest", "Floresta", "14170f 0f120b 0a0c07 1c2016 e6ead9 949a82 fbfdf3 a7c957 343d24", "f7f8f2 eef0e5 e3e6d6 ffffff 1e2414 636b51 0c1005 5b7f1a e2ebc8"),
        AppTheme("graphite", "Grafite", "16181d 111317 0c0d10 1f2228 e1e3e8 8b9099 ffffff c3c8d2 363a44", "f7f8f9 eef0f2 e3e6ea ffffff 1a1c21 5f646d 000000 3b4250 dde1e7"),
    ]
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    /// "#rrggbb" ou "#rrggbbaa"
    init(css: String) {
        let s = css.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let v = UInt64(s, radix: 16) ?? 0
        if s.count == 8 {
            self.init(.sRGB, red: Double(v >> 24 & 255) / 255, green: Double(v >> 16 & 255) / 255, blue: Double(v >> 8 & 255) / 255, opacity: Double(v & 255) / 255)
        } else {
            self.init(hex: UInt32(truncatingIfNeeded: v))
        }
    }
    var css: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        let c = [r, g, b].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        let base = String(format: "#%02x%02x%02x", c[0], c[1], c[2])
        return a < 0.999 ? base + String(format: "%02x", Int((a * 255).rounded())) : base
    }
}

private struct PaletteKey: EnvironmentKey { static let defaultValue = AppTheme.all[0].dark }
extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// Aplica tema (paleta + claro/escuro) à raiz e a cada folha apresentada.
struct Themed: ViewModifier {
    @AppStorage("theme") private var theme = "prisma"
    @AppStorage("appearance") private var appearance = "auto"
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let t = AppTheme.all.first { $0.id == theme } ?? AppTheme.all[0]
        let dark = appearance == "dark" || (appearance == "auto" && scheme == .dark)
        let p = dark ? t.dark : t.light
        content
            .environment(\.palette, p)
            .tint(p.accent)
            .foregroundStyle(p.text)
            .preferredColorScheme(appearance == "auto" ? nil : (appearance == "dark" ? .dark : .light))
            // As barras de navegação já criadas só acompanham a troca pela janela.
            .onChange(of: appearance) { _, a in
                for case let w as UIWindowScene in UIApplication.shared.connectedScenes { for v in w.windows { v.overrideUserInterfaceStyle = a == "auto" ? .unspecified : a == "dark" ? .dark : .light } }
            }
    }
}
extension View {
    func themed() -> some View { modifier(Themed()) }
    /// Fundo do tema em Form/List.
    func gcpForm() -> some View { modifier(ThemedForm()) }
}

private struct ThemedForm: ViewModifier {
    @Environment(\.palette) private var p
    func body(content: Content) -> some View { content.scrollContentBackground(.hidden).background(p.background.ignoresSafeArea()).barTheme() }
}
/// Barra de navegação no claro/escuro escolhido, mesmo se a troca acontecer com a tela aberta.
private struct BarTheme: ViewModifier {
    @AppStorage("appearance") private var appearance = "auto"
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View { content.toolbarColorScheme(appearance == "auto" ? scheme : appearance == "dark" ? .dark : .light, for: .navigationBar) }
}
extension View { func barTheme() -> some View { modifier(BarTheme()) } }
