import Foundation

/// Elementos prontos, textos animados e modelos por finalidade.
enum FilmCatalog {
    struct Social { let id, name, label, icon, bg, fg: String }
    static let social: [Social] = [
        Social(id: "subscribe", name: "Inscreva-se", label: "INSCREVA-SE", icon: "bell", bg: "#ff0033", fg: "#fff"),
        Social(id: "like", name: "Curtir", label: "CURTIR", icon: "thumbsUp", bg: "#1877f2", fg: "#fff"),
        Social(id: "share", name: "Compartilhar", label: "COMPARTILHAR", icon: "share", bg: "#00b894", fg: "#fff"),
        Social(id: "follow", name: "Seguir", label: "SEGUIR", icon: "user", bg: "#e1306c", fg: "#fff"),
        Social(id: "comment", name: "Comentar", label: "COMENTE", icon: "mail", bg: "#6c5ce7", fg: "#fff"),
        Social(id: "save", name: "Salvar", label: "SALVAR", icon: "download", bg: "#111", fg: "#fff"),
        Social(id: "link", name: "Link na bio", label: "LINK NA BIO", icon: "link", bg: "#fff", fg: "#111"),
        Social(id: "swipe", name: "Arraste para cima", label: "ARRASTE PARA CIMA", icon: "arrowUp", bg: "rgba(0,0,0,.55)", fg: "#fff"),
        Social(id: "live", name: "Ao vivo", label: "AO VIVO", icon: "activity", bg: "#e11d48", fg: "#fff"),
        Social(id: "new", name: "Novo vídeo", label: "NOVO VÍDEO", icon: "play", bg: "#ffd60a", fg: "#111"),
        Social(id: "handle", name: "Perfil (@)", label: "@seuperfil", icon: "user", bg: "rgba(255,255,255,.92)", fg: "#111"),
        Social(id: "hashtag", name: "Hashtag", label: "#tendência", icon: "tag", bg: "rgba(0,0,0,.6)", fg: "#fff"),
    ]
    static let iconNames: [String] = "heart star check x arrowUp arrowRight zap sparkles music camera film mic bell flag mapPin clock calendar user users home search share download link mail phone globe tag gift trophy sun moon cloud umbrella coffee cart lock key info alert thumbsUp play pause headphones magnet activity".split(separator: " ").map(String.init)
    static let keyCombos = ["Ctrl + C", "Ctrl + V", "Ctrl + Z", "Ctrl + S", "Alt + Tab", "⌘ + Space", "Ctrl + Shift + P", "Enter", "Esc"]

    typealias Edit = (inout FilmOverlay) -> Void

    static func make(_ kind: FilmOverlay.Kind, _ edit: Edit = { _ in }) -> FilmOverlay {
        var o = FilmOverlay(kind)
        switch kind {
        case .emoji: o.emoji = "😀"; o.size = 0.18
        case .icon: o.icon = "heart"; o.color = "#ffffff"; o.bg = "#ff3b30"; o.size = 0.14
        case .social: o.social = "subscribe"; o.size = 0.07; o.y = 0.82; o.loop = "pulse"
        case .text: applyPreset("title", to: &o)
        case .shape: o.color = "#ffd60a"; o.animIn = "fade"
        case .keys: o.keys = "Ctrl + C"; o.size = 0.06; o.y = 0.85
        case .draw: o.color = "#ff3b30"; o.animIn = "drawon"
        case .frame: o.frame = "viewfinder"; o.animIn = "fade"; o.len = 6
        case .progress: o.color = "#ff3b30"; o.y = 0.985; o.h = 0.015; o.w = 1; o.whole = true; o.animIn = "none"; o.animOut = "none"
        case .cursor: o.click = "ripple"; o.clicks = [1]; o.size = 0.06; o.accent = "#ffd60a"; o.animIn = "fade"; o.len = 3
        }
        edit(&o)
        return o
    }
    static func text(_ preset: String, _ edit: Edit = { _ in }) -> FilmOverlay {
        var o = FilmOverlay(.text)
        applyPreset(preset, to: &o)
        edit(&o)
        return o
    }
    static func frame(_ id: String) -> FilmOverlay {
        make(.frame) { o in
            o.frame = id
            switch id {
            case "live": o.text = L("AO VIVO")
            case "rec": o.text = L("GRAVANDO")
            case "breaking": o.text = L("URGENTE"); o.text2 = L("Acompanhe as últimas informações"); o.text3 = L("Mais detalhes a qualquer momento")
            case "cctv": o.text = "CAM 01"
            case "call": o.text = L("Você")
            case "story": o.text = L("@seuperfil")
            default: break
            }
        }
    }
    static let framesWithText: Set<String> = ["live", "rec", "breaking", "cctv", "call", "story", "polaroid", "vhs"]

    static func shape(_ id: String) -> FilmOverlay {
        make(.shape) { o in
            o.shape = id
            o.color = id == "highlight" ? "#ffd60a" : "#ff3b30"
            o.fill = ["speech", "star", "heart", "burst"].contains(id)
            let line = id == "line" || id == "arrow"
            o.w = line ? 0.3 : 0.28; o.h = line ? 0.06 : 0.22
        }
    }

    static let cursorPresets: [(id: String, name: String)] = [
        ("arrow", "Seta"), ("arrowDark", "Seta escura"), ("hand", "Mãozinha"), ("click", "Seta com clique"), ("clickDark", "Seta escura com clique"),
        ("handClick", "Mãozinha com clique"), ("halo", "Destaque + clique"), ("double", "Clique duplo"), ("right", "Clique direito"),
        ("touch", "Toque (celular)"), ("move", "Mover e clicar"), ("moveHand", "Mãozinha: mover e clicar"),
    ]
    static func cursor(_ id: String) -> FilmOverlay {
        make(.cursor) { o in
            func set(_ c: String, _ k: String, _ halo: Bool = false) { o.cursor = c; o.click = k; o.halo = halo }
            func path(_ a: (Double, Double), _ b: (Double, Double)) {
                o.clicks = [1.4]
                o.kf = [FilmKeyframe(t: 0, x: a.0, y: a.1, scale: 1, rot: 0, opacity: 1), FilmKeyframe(t: 1.1, x: b.0, y: b.1, scale: 1, rot: 0, opacity: 1)]
            }
            switch id {
            case "arrow", "arrowDark", "hand": set(id, "none"); o.clicks = []
            case "clickDark": set("arrowDark", "ring")
            case "handClick": set("hand", "ring")
            case "halo": set("arrow", "ripple", true)
            case "double": set("arrow", "double")
            case "right": set("arrow", "right")
            case "touch": set("touch", "tap")
            case "move": path((0.28, 0.75), (0.58, 0.42))
            case "moveHand": set("hand", "ring", true); path((0.72, 0.8), (0.45, 0.45))
            default: break
            }
        }
    }

    static let textPresets: [(id: String, name: String)] = [
        ("title", "Título"), ("subtitle", "Subtítulo"), ("caption", "Legenda"), ("lower", "Nome e cargo"), ("breaking", "Plantão"), ("ticker", "Letreiro"),
        ("quote", "Citação"), ("badge", "Selo"), ("callout", "Chamada"), ("step", "Passo a passo"), ("price", "Preço"), ("counter", "Contador"),
        ("timer", "Cronômetro"), ("score", "Placar"), ("location", "Local"), ("date", "Data e hora"), ("comic", "Quadrinhos"), ("neon", "Neon"),
        ("outline", "Contorno"), ("typewriter", "Máquina de escrever"), ("glitch", "Falha digital"), ("horror", "Terror"), ("cinematic", "Cinematográfico"),
        ("handwritten", "Manuscrito"), ("hashtag", "Hashtag"), ("mention", "Menção"), ("chapter", "Capítulo"), ("credits", "Créditos rolando"),
    ]
    static func applyPreset(_ id: String, to o: inout FilmOverlay) {
        o.preset = id; o.text = ""; o.font = "sans"; o.weight = 700; o.color = "#ffffff"; o.animIn = "pop"; o.style = ""
        func set(_ text: String, _ size: Double, _ style: String = "", color: String = "#ffffff", accent: String = "", anim: String = "pop", loop: String = "none",
                 font: String = "sans", weight: Double = 700, x: Double = 0.5, y: Double = 0.5, sub: String = "", shadow: Bool = false) {
            o.text = L(text); o.size = size; o.style = style; o.color = color; o.accent = accent; o.animIn = anim; o.loop = loop
            o.font = font; o.weight = weight; o.x = x; o.y = y; o.sub = sub.isEmpty ? "" : L(sub); o.shadow = shadow
        }
        switch id {
        case "subtitle": set("Subtítulo", 0.06, anim: "fade", weight: 500, shadow: true)
        case "caption": set("Legenda do vídeo aqui", 0.05, anim: "fade", weight: 600, y: 0.86); o.box = "rgba(0,0,0,.65)"
        case "lower": set("Nome Sobrenome", 0.055, "lower", accent: "#ff3b30", anim: "slideRight", x: 0.3, y: 0.8, sub: "Cargo ou descrição")
        case "breaking": set("Notícia em destaque agora", 0.05, "breaking", accent: "#d90429", anim: "slideLeft", y: 0.82); o.tag = L("URGENTE")
        case "ticker": set("Últimas notícias • Acompanhe a cobertura completa • Mais informações a seguir •", 0.04, "ticker", color: "#111111", accent: "#ffd60a", anim: "none", y: 0.95)
        case "quote": set("“Uma frase marcante fica aqui.”", 0.06, "quote", anim: "fade", font: "serif", weight: 500, sub: "— Autor")
        case "badge": set("AO VIVO", 0.04, "badge", accent: "#e11d48", loop: "blink", x: 0.12, y: 0.1)
        case "callout": set("Olhe aqui!", 0.05, "callout", color: "#111111", accent: "#ffd60a", loop: "float")
        case "step": set("Primeiro passo", 0.055, "step", accent: "#3a86ff", anim: "slideRight", x: 0.3, y: 0.2); o.num = "1"
        case "price": set("R$ 99,90", 0.07, "price", color: "#111111", accent: "#ffd60a", loop: "pulse", sub: "OFERTA")
        case "counter": set("0", 0.14, "counter", anim: "none", weight: 900, shadow: true); o.from = 0; o.to = 100
        case "timer": set("10", 0.12, "timer", anim: "none", weight: 900, shadow: true); o.from = 10
        case "score": set("CASA", 0.045, "score", accent: "#0f172a", anim: "slideUp", x: 0.2, y: 0.08); o.text2 = L("VISITA"); o.s1 = "2"; o.s2 = "1"
        case "location": set("São Paulo, Brasil", 0.045, "location", accent: "#ff3b30", anim: "fade", x: 0.22, y: 0.9)
        case "date": set("", 0.045, "date", color: "#ffb703", anim: "fade", font: "mono", x: 0.82, y: 0.92)
        case "comic": set("POW!", 0.13, "comic", color: "#111111", accent: "#ffd60a", anim: "bounce", loop: "wiggle", font: "round", weight: 900)
        case "neon": set("NEON", 0.1, "neon", color: "#ff2bd6", anim: "fade", loop: "glow")
        case "outline": set("CONTORNO", 0.1, "outline", anim: "zoom", weight: 900)
        case "typewriter": set("Era uma vez...", 0.06, anim: "typewriter", font: "mono", shadow: true)
        case "glitch": set("GLITCH", 0.1, "glitch", anim: "none", weight: 900)
        case "horror": set("NÃO OLHE PARA TRÁS", 0.08, "horror", color: "#c1121f", anim: "fade", loop: "shake", font: "serif")
        case "cinematic": set("C I N E M A", 0.07, "cinematic", color: "#f1f1f1", anim: "blur", font: "serif", weight: 400)
        case "handwritten": set("com carinho", 0.08, anim: "typewriter", font: "hand", weight: 400, shadow: true)
        case "hashtag": set("#MeuVídeo", 0.06, "tag", accent: "#7c3aed")
        case "mention": set("@seuperfil", 0.055, "tag", color: "#111111", accent: "#ffffff")
        case "chapter": set("Capítulo 1", 0.075, "chapter", accent: "#ffffff", anim: "fade", sub: "O começo")
        case "credits": set("Direção\nSeu Nome\n\nEdição\nGCP Explorer", 0.045, "roll", anim: "none")
        default: set("Título", 0.11, weight: 800, shadow: true)
        }
    }

    struct Template {
        var overlays: [FilmOverlay] = []
        var look: String?, letterbox: Bool?, vignette: Double?, grain: Double?, format: FrameFormat?
        var sound = "pop"
    }
    static let templates: [(id: String, name: String)] = [
        ("news", "Telejornal"), ("sports", "Esportes"), ("education", "Educação"), ("social", "Redes sociais"), ("documentary", "Documentário"),
        ("hollywood", "Abertura de cinema"), ("horror", "Terror"), ("cartoon", "Desenho animado"), ("travel", "Viagem"), ("wedding", "Casamento"),
        ("gaming", "Games"), ("podcast", "Podcast"), ("business", "Negócios"), ("tutorial", "Tutorial"),
    ]
    static func template(_ id: String, title: String = "") -> Template {
        var t = Template()
        func put(_ o: FilmOverlay, _ start: Double, _ len: Double, _ edit: Edit = { _ in }) {
            var o = o
            edit(&o)
            o.start = start; o.len = len
            t.overlays.append(o)
        }
        func or(_ s: String) -> String { title.isEmpty ? L(s) : title }
        func emoji(_ e: String, _ x: Double, _ y: Double, _ loop: String, _ start: Double, _ len: Double, _ edit: Edit = { _ in }) {
            put(make(.emoji) { $0.emoji = e; $0.x = x; $0.y = y; $0.loop = loop }, start, len, edit)
        }
        func social(_ id: String, _ y: Double, _ start: Double, _ len: Double, loop: String = "pulse") {
            put(make(.social) { $0.social = id; $0.y = y; $0.loop = loop }, start, len)
        }
        func progress(_ color: String, _ len: Double, y: Double = 0.985, h: Double = 0.015) {
            put(make(.progress) { $0.color = color; $0.y = y; $0.h = h }, 0, len)
        }
        func cine(_ s: String, _ size: Double, _ color: String, _ start: Double, _ len: Double, _ edit: Edit = { _ in }) {
            put(text("cinematic") { $0.text = L(s); $0.size = size; $0.color = color; $0.animIn = "fade" }, start, len, edit)
        }
        switch id {
        case "news":
            t.look = "none"; t.sound = "news"
            put(text("badge"), 0, 8)
            put(text("breaking") { $0.text = or("Manchete principal do dia") }, 0.4, 7)
            put(text("ticker"), 0, 8)
            put(text("date") { $0.y = 0.08; $0.x = 0.85; $0.color = "#ffffff" }, 0, 8)
        case "sports":
            t.look = "vivid"; t.sound = "sports"
            put(text("score"), 0, 8)
            put(text("outline") { $0.text = or("GOOOL!"); $0.size = 0.16; $0.font = "impact"; $0.animIn = "bounce"; $0.loop = "wiggle" }, 1, 2.5)
            emoji("⚽", 0.82, 0.25, "spin", 1, 2.5)
            put(text("timer") { $0.x = 0.88; $0.y = 0.1; $0.size = 0.07 }, 0, 10)
        case "education":
            t.sound = "education"
            put(text("chapter") { $0.text = or("Aula 1"); $0.sub = L("Introdução ao tema") }, 0, 3.5)
            put(text("step") { $0.text = L("Conceito principal") }, 3.5, 4)
            put(text("step") { $0.text = L("Exemplo prático"); $0.num = "2"; $0.y = 0.32 }, 4.5, 3)
            put(shape("highlight"), 5, 2.5) { $0.w = 0.35; $0.h = 0.08; $0.y = 0.6; $0.animIn = "drawon" }
            progress("#3a86ff", 8)
        case "social":
            t.format = .portrait
            put(text("outline") { $0.text = or("Você precisa ver isso!"); $0.y = 0.18; $0.size = 0.045; $0.weight = 800; $0.animIn = "pop" }, 0, 3)
            social("like", 0.72, 1.2, 3); social("subscribe", 0.82, 2, 4); social("handle", 0.92, 0, 6, loop: "none")
            emoji("🔥", 0.82, 0.3, "float", 0.6, 3)
            progress("#ffffff", 6, y: 0.005, h: 0.008)
        case "documentary":
            t.letterbox = true; t.look = "cinema"; t.vignette = 0.3; t.sound = "documentary"
            put(text("cinematic") { $0.text = or("H I S T Ó R I A S"); $0.y = 0.45 }, 0, 4)
            put(text("lower") { $0.text = L("Entrevistado"); $0.sub = L("Especialista"); $0.accent = "#e9c46a" }, 4, 5)
            put(text("location") { $0.text = L("Local da gravação"); $0.accent = "#e9c46a" }, 4.5, 4)
            put(frame("viewfinder"), 9, 3)
        case "hollywood":
            t.letterbox = true; t.look = "cinema"; t.vignette = 0.45; t.grain = 0.2; t.sound = "epic"
            cine("UMA PRODUÇÃO", 0.035, "#d4d4d4", 0, 3)
            cine("SEU ESTÚDIO", 0.06, "#f5f5f5", 3, 3.5) { $0.weight = 700; $0.animIn = "blur" }
            cine("O FILME", 0.14, "#f8e7b5", 6.5, 5) { if !title.isEmpty { $0.text = title.uppercased() }; $0.weight = 700; $0.animIn = "zoom"; $0.loop = "glow"; $0.inDur = 1.6 }
            cine("EM BREVE", 0.035, "#bdbdbd", 8.5, 3) { $0.y = 0.72 }
        case "horror":
            t.look = "bw"; t.vignette = 0.7; t.grain = 0.35; t.sound = "horror"
            put(text("horror") { if !title.isEmpty { $0.text = title } }, 0.5, 5)
            put(frame("tv"), 0, 8)
            emoji("👻", 0.85, 0.75, "float", 3, 3) { $0.size = 0.12; $0.animIn = "fade"; $0.opacity = 0.7 }
        case "cartoon":
            t.look = "vivid"; t.sound = "cartoon"
            put(text("comic") { if !title.isEmpty { $0.text = title } }, 0, 2.2)
            put(frame("comic"), 0, 6)
            put(shape("speech"), 2.2, 3) { $0.color = "#ffffff"; $0.w = 0.32; $0.h = 0.18; $0.x = 0.72; $0.y = 0.25; $0.animIn = "pop" }
            put(text("title") { $0.text = L("Oi!"); $0.size = 0.07; $0.color = "#111111"; $0.font = "round"; $0.weight = 900; $0.x = 0.72; $0.y = 0.235; $0.shadow = false }, 2.3, 2.9)
            emoji("⭐", 0.2, 0.2, "spin", 0.5, 3)
        case "travel":
            t.look = "warm"; t.sound = "travel"
            put(text("location") { $0.text = or("Destino incrível") }, 0.5, 5)
            put(text("handwritten") { $0.text = L("Diário de viagem"); $0.y = 0.25 }, 0, 4)
            emoji("✈️", 0.15, 0.15, "float", 0.3, 4) { $0.animIn = "slideRight" }
            put(frame("polaroid"), 5, 4) { $0.text = L("Memórias") }
        case "wedding":
            t.look = "dream"; t.vignette = 0.25; t.sound = "romantic"
            put(text("handwritten") { $0.text = or("Ana & João"); $0.size = 0.1; $0.color = "#fff8f0"; $0.loop = "glow" }, 0, 5)
            cine("Para sempre", 0.04, "#ffe8d6", 1.2, 3.8) { $0.y = 0.62 }
            emoji("💍", 0.5, 0.28, "heartbeat", 0.5, 4) { $0.size = 0.12 }
        case "gaming":
            t.look = "vivid"; t.sound = "gaming"
            put(text("glitch") { $0.text = or("GAME ON") }, 0, 3)
            put(text("neon") { $0.text = "LEVEL UP!"; $0.color = "#39ff14"; $0.y = 0.75; $0.size = 0.08 }, 2.5, 3)
            put(frame("neonframe"), 0, 6) { $0.color = "#a855f7" }
            emoji("🎮", 0.85, 0.2, "wiggle", 0.5, 4)
        case "podcast":
            t.sound = "podcast"
            put(text("lower") { $0.text = or("Nome do Podcast"); $0.sub = L("Episódio 1"); $0.accent = "#8b5cf6" }, 0.5, 6)
            emoji("🎙️", 0.88, 0.15, "pulse", 0, 7) { $0.size = 0.12 }
            progress("#8b5cf6", 7)
        case "business":
            t.look = "cool"; t.sound = "corporate"
            put(text("title") { $0.text = or("Resultados do Trimestre"); $0.size = 0.08; $0.animIn = "slideUp" }, 0, 3.5)
            put(text("counter") { $0.to = 250; $0.suffix = "%"; $0.y = 0.6; $0.color = "#22c55e" }, 1, 3)
            put(shape("arrow"), 1.5, 2.5) { $0.color = "#22c55e"; $0.w = 0.25; $0.h = 0.05; $0.x = 0.75; $0.y = 0.62; $0.rot = -25; $0.animIn = "drawon" }
            put(text("lower") { $0.text = L("Apresentador"); $0.sub = L("Diretor"); $0.accent = "#0ea5e9" }, 4, 4)
        default:
            t.sound = "education"
            put(text("step") { $0.text = L("Abra o menu") }, 0, 3)
            put(make(.keys) { $0.keys = "Ctrl + Shift + P" }, 0.6, 2.4)
            put(shape("rect"), 1, 2.5) { $0.w = 0.22; $0.h = 0.14; $0.x = 0.62; $0.y = 0.45; $0.animIn = "drawon" }
            put(shape("spotlight"), 3, 2.5) { $0.w = 0.3; $0.h = 0.25; $0.x = 0.62; $0.y = 0.45 }
            put(text("step") { $0.text = L("Escolha a opção"); $0.num = "2" }, 3, 3)
        }
        return t
    }
}
