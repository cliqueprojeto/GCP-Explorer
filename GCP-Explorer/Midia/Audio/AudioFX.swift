import Foundation

struct AudioFXParam: Identifiable {
    enum Unit { case seconds, db, percent, hertz, milliseconds, ratio, semitones, times, gateDb, lufs }
    let key: String, label: String
    let min: Double, max: Double, step: Double, value: Double
    let unit: Unit
    var id: String { key }
    init(_ key: String, _ label: String, _ min: Double, _ max: Double, _ step: Double, _ value: Double, _ unit: Unit) {
        self.key = key; self.label = label; self.min = min; self.max = max; self.step = step; self.value = value; self.unit = unit
    }
    func show(_ v: Double) -> String {
        switch unit {
        case .seconds: String(format: "%.2f s", v)
        case .db: String(format: v > 0 ? "+%.1f dB" : "%.1f dB", v)
        case .gateDb: v <= min ? L("Automático") : String(format: "%.0f dB", v)
        case .percent: "\(Int((v * 100).rounded()))%"
        case .hertz: v >= 1000 ? String(format: "%.1f kHz", v / 1000) : "\(Int(v)) Hz"
        case .milliseconds: "\(Int(v)) ms"
        case .ratio: String(format: "%.1f:1", v)
        case .semitones: String(format: v > 0 ? "+%.1f st" : "%.1f st", v)
        case .times: String(format: "%.2f×", v)
        case .lufs: String(format: "%.0f LUFS", v)
        }
    }
}

struct AudioFXDef: Identifiable {
    let id: String, label: String, icon: String
    /// Age sempre no áudio inteiro.
    var whole = false
    var params: [AudioFXParam] = []
    /// Muda a duração do trecho.
    var reshapes: Bool { ["trimsil", "pauses", "speed"].contains(id) }
}

/// Efeitos do estúdio. `apply` é o ponto de entrada para o assistente e outros módulos.
enum AudioFX {
    typealias Progress = @Sendable (Double) -> Void
    typealias Source = () throws -> AudioBlockReader

    static let all: [AudioFXDef] = [
        AudioFXDef(id: "voice", label: "Realçar voz", icon: "person.wave.2", params: [
            AudioFXParam("low", "Corte de graves", 40, 250, 5, 85, .hertz), AudioFXParam("pres", "Presença (clareza)", 0, 9, 0.5, 3, .db), AudioFXParam("mud", "Tirar o 'abafado'", -8, 0, 0.5, -2.5, .db)]),
        AudioFXDef(id: "denoise", label: "Remover ruído", icon: "sparkles", params: [AudioFXParam("amount", "Intensidade", 0.1, 1, 0.05, 0.8, .percent)]),
        AudioFXDef(id: "normalize", label: "Normalizar", icon: "arrow.up.and.down.and.arrow.left.and.right", params: [AudioFXParam("db", "Pico desejado", -12, 0, 0.5, -1, .db)]),
        AudioFXDef(id: "loudness", label: "Equalizar volume", icon: "speaker.wave.3", params: [AudioFXParam("lufs", "Volume percebido", -30, -8, 1, -16, .lufs)]),
        AudioFXDef(id: "gain", label: "Volume…", icon: "speaker.plus", params: [AudioFXParam("db", "Ganho", -24, 24, 0.5, 3, .db)]),
        AudioFXDef(id: "eq", label: "Equalizador", icon: "slider.vertical.3", params: [
            AudioFXParam("b1", "Graves (100 Hz)", -12, 12, 0.5, 0, .db), AudioFXParam("b2", "Médio-graves (400 Hz)", -12, 12, 0.5, 0, .db), AudioFXParam("b3", "Médios (1 kHz)", -12, 12, 0.5, 0, .db),
            AudioFXParam("b4", "Médio-agudos (3,5 kHz)", -12, 12, 0.5, 0, .db), AudioFXParam("b5", "Agudos (10 kHz)", -12, 12, 0.5, 0, .db)]),
        AudioFXDef(id: "hp", label: "Cortar graves", icon: "line.diagonal", params: [AudioFXParam("f", "Frequência", 20, 500, 5, 80, .hertz)]),
        AudioFXDef(id: "comp", label: "Compressor", icon: "rectangle.compress.vertical", params: [
            AudioFXParam("th", "Limiar", -50, 0, 1, -20, .db), AudioFXParam("ratio", "Proporção", 1, 20, 0.5, 3, .ratio), AudioFXParam("at", "Ataque", 1, 100, 1, 8, .milliseconds), AudioFXParam("rel", "Liberação", 20, 1000, 10, 150, .milliseconds)]),
        AudioFXDef(id: "limiter", label: "Limitador", icon: "arrow.down.to.line", params: [
            AudioFXParam("db", "Ganho", 0, 18, 0.5, 0, .db), AudioFXParam("ceil", "Teto", -12, 0, 0.1, -1, .db), AudioFXParam("rel", "Liberação", 20, 500, 10, 80, .milliseconds)]),
        AudioFXDef(id: "gate", label: "Portão de ruído", icon: "door.left.hand.closed", params: [
            AudioFXParam("th", "Limiar", -80, -10, 1, -80, .gateDb), AudioFXParam("floor", "Redução no silêncio", -80, 0, 1, -30, .db), AudioFXParam("rel", "Liberação", 20, 1000, 10, 120, .milliseconds)]),
        AudioFXDef(id: "deesser", label: "Suavizar “s” (de-esser)", icon: "waveform.badge.minus", params: [
            AudioFXParam("f", "Frequência", 3000, 10000, 100, 5500, .hertz), AudioFXParam("th", "Limiar", -60, -10, 1, -35, .db), AudioFXParam("cut", "Redução máxima", 1, 24, 1, 10, .db)]),
        AudioFXDef(id: "speed", label: "Velocidade e tom", icon: "speedometer", params: [
            AudioFXParam("rate", "Velocidade", 0.25, 4, 0.05, 1, .times), AudioFXParam("semi", "Tom", -12, 12, 0.5, 0, .semitones)]),
        AudioFXDef(id: "echo", label: "Eco", icon: "repeat", params: [
            AudioFXParam("delay", "Atraso", 0.05, 1.5, 0.01, 0.32, .seconds), AudioFXParam("fb", "Repetições", 0, 0.9, 0.05, 0.35, .percent), AudioFXParam("mix", "Mistura", 0, 1, 0.05, 0.35, .percent)]),
        AudioFXDef(id: "room", label: "Reverb de sala", icon: "house", params: [
            AudioFXParam("size", "Tamanho do ambiente", 0.1, 1, 0.05, 0.35, .percent), AudioFXParam("damp", "Abafamento", 0, 1, 0.05, 0.4, .percent), AudioFXParam("mix", "Mistura", 0, 1, 0.05, 0.18, .percent)]),
        AudioFXDef(id: "hall", label: "Reverb de salão", icon: "building.columns", params: [
            AudioFXParam("size", "Tamanho do ambiente", 0.1, 1, 0.05, 0.85, .percent), AudioFXParam("damp", "Abafamento", 0, 1, 0.05, 0.4, .percent), AudioFXParam("mix", "Mistura", 0, 1, 0.05, 0.3, .percent)]),
        AudioFXDef(id: "phone", label: "Efeito telefone", icon: "phone", params: [
            AudioFXParam("low", "Corte de graves", 100, 1000, 10, 400, .hertz), AudioFXParam("high", "Corte de agudos", 1500, 6000, 50, 3200, .hertz)]),
        AudioFXDef(id: "bass", label: "Reforçar graves", icon: "hifispeaker", params: [AudioFXParam("db", "Reforço", 0, 15, 0.5, 5, .db), AudioFXParam("f", "Frequência", 40, 300, 5, 120, .hertz)]),
        AudioFXDef(id: "fadein", label: "Fade de entrada", icon: "arrow.up.right", params: [AudioFXParam("dur", "Duração", 0.1, 10, 0.1, 2, .seconds)]),
        AudioFXDef(id: "fadeout", label: "Fade de saída", icon: "arrow.down.right", params: [AudioFXParam("dur", "Duração", 0.1, 10, 0.1, 2, .seconds)]),
        AudioFXDef(id: "trimsil", label: "Cortar silêncio do início e do fim", icon: "scissors", whole: true, params: [AudioFXParam("th", "Limiar", -70, -20, 1, -45, .db)]),
        AudioFXDef(id: "pauses", label: "Encurtar pausas", icon: "bolt", whole: true, params: [
            AudioFXParam("th", "Limiar", -60, -20, 1, -42, .db), AudioFXParam("min", "Pausa mínima", 0.3, 3, 0.1, 0.9, .seconds), AudioFXParam("keep", "Manter de pausa", 0.1, 1, 0.05, 0.35, .seconds)]),
        AudioFXDef(id: "reverse", label: "Inverter", icon: "arrow.uturn.backward"),
        AudioFXDef(id: "mono", label: "Mono", icon: "speaker", whole: true),
        AudioFXDef(id: "stereo", label: "Estéreo", icon: "speaker.2", whole: true),
    ]
    static func def(_ id: String) -> AudioFXDef? { all.first { $0.id == id } }
    static func values(_ id: String, _ given: [String: Double] = [:]) -> [String: Double] {
        var out: [String: Double] = [:]
        for p in def(id)?.params ?? [] { out[p.key] = Swift.min(p.max, Swift.max(p.min, given[p.key] ?? p.value)) }
        return out
    }

    /// Trechos que o efeito retira (silêncios e pausas); vazio para os demais.
    static func cuts(_ id: String, _ params: [String: Double], _ source: Source) throws -> [Range<Int>] {
        let p = values(id, params)
        let r = try source(), rate = r.sampleRate
        guard id == "trimsil" || id == "pauses" else { return [] }
        let scan = try AudioScan(r)
        return id == "trimsil" ? scan.edgeCuts(thresholdDb: p["th"]!, rate: rate)
            : scan.pauseCuts(thresholdDb: p["th"]!, minSec: p["min"]!, keep: p["keep"]!, rate: rate)
    }

    /// Fonte já com o efeito aplicado. `source` pode ser aberta mais de uma vez (efeitos que medem antes).
    static func reader(_ id: String, _ params: [String: Double], _ source: Source) throws -> AudioBlockReader {
        guard def(id) != nil else { throw AudioStudioError.message(L("Efeito desconhecido: {0}.", id)) }
        let v = values(id, params)
        func p(_ k: String) -> Double { v[k] ?? 0 }
        let src = try source()
        let rate = src.sampleRate, total = src.totalFrames
        func chain(_ c: [AudioProcessor]) -> AudioBlockReader { AudioChainReader(src, c) }
        switch id {
        case "gain": return chain([FXGain(db: p("db")), FXLimiter(rate: rate, ceilingDb: -0.1)])
        case "normalize":
            let peak = try AudioScan(source()).peak
            return peak < 1e-6 ? src : chain([FXGain(db: p("db") - audioDb(peak))])
        case "loudness":
            return chain(AudioLoudness.correction(try AudioLoudness.measure(source()), target: p("lufs"), rate: rate))
        case "voice":
            return chain([FXBiquad(.highpass, p("low"), rate: rate), FXBiquad(.peaking, 250, rate: rate, q: 1, db: p("mud")), FXBiquad(.peaking, 3200, rate: rate, q: 0.9, db: p("pres")),
                          FXCompressor(rate: rate, threshold: -22, ratio: 2.5), FXLimiter(rate: rate, ceilingDb: -0.5)])
        case "denoise": return chain([FXDenoise(profile: try .measure(source()), amount: p("amount"))])
        case "eq":
            let bands: [(FXBiquad.Kind, Double, Double)] = [(.lowshelf, 100, p("b1")), (.peaking, 400, p("b2")), (.peaking, 1000, p("b3")), (.peaking, 3500, p("b4")), (.highshelf, 10000, p("b5"))]
            let used = bands.filter { $0.2 != 0 }.map { FXBiquad($0.0, $0.1, rate: rate, q: $0.0 == .peaking ? 1 : 0.707, db: $0.2) as AudioProcessor }
            return used.isEmpty ? src : chain(used + [FXLimiter(rate: rate)])
        case "hp": return chain([FXBiquad(.highpass, p("f"), rate: rate)])
        case "comp": return chain([FXCompressor(rate: rate, threshold: p("th"), ratio: p("ratio"), attack: p("at") / 1000, release: p("rel") / 1000), FXLimiter(rate: rate)])
        case "limiter": return chain([FXGain(db: p("db")), FXLimiter(rate: rate, ceilingDb: p("ceil"), release: p("rel") / 1000)])
        case "gate":
            let th = p("th") <= -80 ? Swift.min(-20, try AudioScan(source()).noiseFloorDb + 8) : p("th")
            return chain([FXGate(rate: rate, threshold: th, floorDb: p("floor"), release: p("rel") / 1000)])
        case "deesser": return chain([FXDeEsser(rate: rate, freq: p("f"), threshold: p("th"), reductionDb: p("cut"))])
        case "speed":
            return p("rate") == 1 && p("semi") == 0 ? src : try AudioStretchReader(src, rate: p("rate"), semitones: p("semi"))
        case "echo": return chain([FXEcho(rate: rate, delay: p("delay"), feedback: p("fb"), mix: p("mix")), FXLimiter(rate: rate)])
        case "room", "hall": return chain([FXReverb(rate: rate, size: p("size"), damp: p("damp"), mix: p("mix")), FXLimiter(rate: rate)])
        case "phone": return chain([FXBiquad(.highpass, p("low"), rate: rate), FXBiquad(.lowpass, p("high"), rate: rate)])
        case "bass": return chain([FXBiquad(.lowshelf, p("f"), rate: rate, db: p("db")), FXLimiter(rate: rate)])
        case "fadein": return chain([FXFade(fadeIn: true, start: 0, length: Swift.min(total, Int(p("dur") * rate)))])
        case "fadeout":
            let n = Swift.min(total, Int(p("dur") * rate))
            return chain([FXFade(fadeIn: false, start: total - n, length: n)])
        case "trimsil", "pauses": return AudioSkipReader(src, cuts: try cuts(id, params, source))
        case "reverse":
            let tmp = try AudioPaths.temp("rev.gcpraw")
            try AudioRawWriter.write(src, to: tmp)
            let file = try AudioRawFile(tmp)
            AudioPaths.discard(tmp) // o mapeamento continua válido até ser liberado
            return AudioReverseReader(file)
        case "mono": return AudioMixReader(src, channels: 1)
        case "stereo": return AudioMixReader(src, channels: 2)
        default: return src
        }
    }

    /// Aplica um efeito a um arquivo (áudio ou vídeo) e devolve um arquivo novo; o original não muda.
    /// Sem `format`, mantém o do original quando dá para gravar nele (senão M4A).
    static func apply(id: String, params: [String: Double] = [:], to url: URL, format: AudioFileFormat? = nil, progress: Progress? = nil) async throws -> URL {
        try await audioDetached {
            let raw = try AudioPaths.temp("in.gcpraw")
            defer { AudioPaths.discard(raw) }
            try await AudioDecode.raw(url, to: raw) { progress?($0 * 0.4) }
            let file = try AudioRawFile(raw)
            guard file.frames > 0 else { throw AudioStudioError.empty }
            let r = try reader(id, params) { file.reader() }
            let fmt = format ?? AudioFileFormat.matching(url)
            let suffix = L(def(id)?.label ?? id).replacingOccurrences(of: "…", with: "")
            let out = try AudioPaths.temp("\(AudioPaths.stem(url.lastPathComponent)) - \(suffix).\(fmt.ext)")
            try await AudioEncode.write(r, to: out, format: fmt, tags: await AudioTags.read(url)) { progress?(0.4 + $0 * 0.6) }
            return out
        }
    }
}
