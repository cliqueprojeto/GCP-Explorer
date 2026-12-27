import Accelerate
import Foundation
import os

/// Pedido de faixa ao motor. `key` é única por pedido (a mesma faixa pode repetir).
struct MusicTrackRequest {
    let key: UUID
    let open: () throws -> MusicPCMSource
    var gain: Float = 1
}

struct MusicStreamState {
    var key: UUID?
    var position: Double = 0
    var duration: Double = 0
    var sourceRate: Double = 0
    var ended = false
    var nextReady = false
    var error: String?
}

/// Decodifica a fila num anel (≈1,5 s) e o render de áudio o consome. Faixas da mesma taxa são
/// lidas como um fluxo só: a primeira amostra da próxima vem logo após a última da atual.
final class MusicStream {
    let rate: Double
    var gapless = true
    var crossfade: Double = 0

    private struct Segment { let start: Int64; let key: UUID; let fileStart: Double; let duration: Double; let sourceRate: Double }
    private final class Deck {
        let request: MusicTrackRequest, source: MusicPCMSource
        init(_ r: MusicTrackRequest) throws { request = r; source = try r.open(); if source.length <= 0 { throw MusicFormatError.empty } }
        var duration: Double { Double(source.length) / source.sampleRate }
    }
    /// Uma sequência contínua de faixas com a mesma taxa, com o conversor compartilhado.
    private final class Lane {
        var deck: Deck
        let resampler: MusicResampler?
        var inputRead: Int64 = 0, produced: Int64 = 0, finished = false
        /// Trocas de faixa ainda não anunciadas, em quadros de entrada.
        var cuts: [(Int64, Deck)] = []
        init(_ d: Deck, rate: Double) throws {
            deck = d
            resampler = d.source.sampleRate == rate ? nil : try MusicResampler(from: d.source.sampleRate, to: rate)
        }
    }

    private let queue = DispatchQueue(label: "gcp.music.decode", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var lane: Lane?
    private var fading: (lane: Lane, done: Int, total: Int)?
    private var next: Deck?
    private var failure: String?
    private let tL = MusicFloats(1024), tR = MusicFloats(1024), fL = MusicFloats(1024), fR = MusicFloats(1024)

    // Compartilhado com o render, sob `lock` (cópias curtas).
    private let cap: Int
    private let ringL, ringR: MusicFloats
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var writeAt: Int64 = 0, readAt: Int64 = 0, endAt: Int64 = .max
    private var segments: [Segment] = []
    private(set) var epoch = 0
    private var nextReady = false

    init(rate: Double) {
        self.rate = rate
        cap = max(16384, Int(rate * 1.5))
        ringL = .init(cap); ringR = .init(cap)
        lock = .allocate(capacity: 1); lock.initialize(to: os_unfair_lock())
    }
    deinit { timer?.cancel(); lock.deallocate() }

    private func locked<T>(_ f: () -> T) -> T { os_unfair_lock_lock(lock); defer { os_unfair_lock_unlock(lock) }; return f() }

    // MARK: Controle (qualquer thread)

    func startFilling() {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(60), leeway: .milliseconds(20))
            t.setEventHandler { [weak self] in self?.fill() }
            t.resume()
            self.timer = t
        }
    }
    func stopFilling() { queue.async { [weak self] in self?.timer?.cancel(); self?.timer = nil } }
    /// Espera a fila de decodificação (testes e troca de grafo).
    func sync() { queue.sync {} }
    func fillNow() { queue.sync { fill() } }

    /// Abre e posiciona. `done` recebe o erro de abertura, se houver.
    func load(_ request: MusicTrackRequest, at seconds: Double, done: @escaping (Error?) -> Void = { _ in }) {
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let deck = try Deck(request)
                try self.begin(deck, at: seconds)
                self.next = nil; self.locked { self.nextReady = false }
                self.fill()
                done(nil)
            } catch { done(error) }
        }
    }

    /// Próxima da fila (nil = nenhuma). Se outra já entrou no anel, refaz a partir da posição atual.
    func setNext(_ request: MusicTrackRequest?) {
        queue.async { [weak self] in
            guard let self, self.lane != nil else { return }
            let (cur, last, pos, over) = self.locked { () -> (UUID?, UUID?, Double, Bool) in
                let s = self.currentSegment()
                return (s?.key, self.segments.last?.key, s.map { $0.fileStart + Double(self.readAt - $0.start) / self.rate } ?? 0, self.endAt != .max)
            }
            // Falha ao abrir: a fila tenta de novo e avisa quando chegar nela.
            self.next = request.flatMap { try? Deck($0) }
            if let cur, last != cur, let deck = self.deck(cur) { try? self.begin(deck, at: pos) }
            else if over, self.next != nil { self.locked { if self.readAt < self.endAt { self.endAt = .max } } }
            self.locked { self.nextReady = self.next != nil }
            self.fill()
        }
    }

    func seek(to seconds: Double) {
        queue.async { [weak self] in
            guard let self, let key = self.locked({ self.currentSegment()?.key }), let deck = self.deck(key) else { return }
            // Se a próxima já entrou no anel, ela volta a ser a próxima.
            if let l = self.lane, l.deck.request.key != key, self.next == nil { self.next = try? Deck(l.deck.request) }
            do { try self.begin(deck, at: seconds) } catch { self.failure = error.localizedDescription }
            self.locked { self.nextReady = self.next != nil }
            self.fill()
        }
    }

    func state() -> MusicStreamState {
        locked {
            var s = MusicStreamState()
            if let seg = currentSegment() {
                s.key = seg.key; s.duration = seg.duration; s.sourceRate = seg.sourceRate
                s.position = min(seg.duration, seg.fileStart + Double(readAt - seg.start) / rate)
            }
            s.ended = readAt >= endAt; s.nextReady = nextReady; s.error = failure
            return s
        }
    }
    var buffered: Double { locked { Double(writeAt - readAt) / rate } }

    // MARK: Decodificação (fila própria)

    private var decks: [Deck] = []
    private func deck(_ key: UUID) -> Deck? { decks.last { $0.request.key == key } }
    private func remember(_ d: Deck) { decks.removeAll { $0.request.key == d.request.key }; decks.append(d); if decks.count > 3 { decks.removeFirst() } }

    private func begin(_ deck: Deck, at seconds: Double) throws {
        let t = max(0, min(deck.duration, seconds.isFinite ? seconds : 0))
        try deck.source.seek(to: Int64(t * deck.source.sampleRate))
        lane = try Lane(deck, rate: rate)
        fading = nil; failure = nil
        remember(deck)
        locked {
            readAt = writeAt; endAt = .max; epoch += 1
            segments = [Segment(start: writeAt, key: deck.request.key, fileStart: t, duration: deck.duration, sourceRate: deck.source.sampleRate)]
        }
    }

    private func currentSegment() -> Segment? { segments.last { $0.start <= readAt } ?? segments.first }

    /// Lê entrada da faixa; no fim, passa à próxima se ela tiver a mesma taxa.
    private func pullInput(_ lane: Lane, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ count: Int) throws -> Int {
        while true {
            let n = try lane.deck.source.read(l, r, count: count)
            if n > 0 {
                var g = lane.deck.request.gain
                if g != 1 { vDSP_vsmul(l, 1, &g, l, 1, vDSP_Length(n)); vDSP_vsmul(r, 1, &g, r, 1, vDSP_Length(n)) }
                lane.inputRead += Int64(n)
                return n
            }
            guard gapless, let nx = next, nx.source.sampleRate == lane.deck.source.sampleRate, lane === self.lane else { return 0 }
            try nx.source.seek(to: 0)
            next = nil; locked { nextReady = false }
            lane.deck = nx; remember(nx)
            lane.cuts.append((lane.inputRead, nx))
        }
    }

    private func produce(_ lane: Lane, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ count: Int) throws -> Int {
        if lane.finished { return 0 }
        let n: Int
        if let rs = lane.resampler { n = try rs.pull(l, r, count: count) { try self.pullInput(lane, $0, $1, $2) } }
        else { n = try pullInput(lane, l, r, count) }
        if n == 0 { lane.finished = true }
        lane.produced += Int64(n)
        return n
    }

    private func announce(_ d: Deck, at start: Int64) {
        let s = Segment(start: start, key: d.request.key, fileStart: 0, duration: d.duration, sourceRate: d.source.sampleRate)
        locked { segments.append(s) }
    }

    private func fill() {
        guard lane != nil else { return }
        while true {
            let (free, over) = locked { (cap - Int(writeAt - readAt), endAt != .max) }
            if over || free < 1024 { return }
            do { if try !step() { return } }
            catch {
                failure = error.localizedDescription
                locked { endAt = writeAt }
                return
            }
        }
    }

    private func step() throws -> Bool {
        guard let lane else { return false }
        // Início da transição suave.
        if crossfade > 0, fading == nil, let nx = next, lane.cuts.isEmpty {
            let src = lane.deck.source, total = Double(src.length) / src.sampleRate
            let segStart = locked { segments.last }
            let made = (segStart?.fileStart ?? 0) + Double(writeAt - (segStart?.start ?? 0)) / rate
            let span = min(crossfade, total / 3, nx.duration / 3)
            if total - made <= span, total - made > 0.05 {
                try nx.source.seek(to: 0)
                next = nil; locked { nextReady = false }
                remember(nx)
                fading = (lane, 0, max(1, Int((total - made) * rate)))
                self.lane = try Lane(nx, rate: rate)
                announce(nx, at: writeAt)
                return true
            }
        }
        var n = try produce(lane, tL.p, tR.p, 1024)
        if n == 0 {
            // Taxa diferente (ou emenda desligada): a próxima começa em outro conversor, na amostra seguinte.
            if let nx = next {
                try nx.source.seek(to: 0)
                next = nil; locked { nextReady = false }
                remember(nx)
                self.lane = try Lane(nx, rate: rate)
                announce(nx, at: writeAt)
                return true
            }
            locked { endAt = writeAt }
            return false
        }
        if var f = fading {
            let m = try produce(f.lane, fL.p, fR.p, n)
            for i in 0..<n {
                let x = min(1, Float(f.done + i) / Float(f.total)) * .pi / 2
                let a = i < m ? cosf(x) : 0, b = sinf(x)
                tL.p[i] = tL.p[i] * b + (i < m ? fL.p[i] * a : 0)
                tR.p[i] = tR.p[i] * b + (i < m ? fR.p[i] * a : 0)
            }
            f.done += n
            fading = f.done >= f.total ? nil : f
        }
        // Trocas dentro deste bloco, convertidas para a taxa de saída.
        let base = writeAt - (lane.produced - Int64(n))
        for (cut, d) in lane.cuts {
            let out = lane.resampler == nil ? cut : Int64((Double(cut) * rate / d.source.sampleRate).rounded())
            announce(d, at: base + out)
        }
        lane.cuts.removeAll()
        n = min(n, 1024)
        locked {
            let at = Int(writeAt % Int64(cap)), first = min(n, cap - at), sz = MemoryLayout<Float>.size
            memcpy(ringL.p + at, tL.p, first * sz); memcpy(ringR.p + at, tR.p, first * sz)
            if n > first { memcpy(ringL.p, tL.p + first, (n - first) * sz); memcpy(ringR.p, tR.p + first, (n - first) * sz) }
            writeAt += Int64(n)
            if segments.count > 6 { segments.removeFirst(segments.count - 6) }
        }
        return true
    }

    // MARK: Consumo (render)

    /// Devolve os quadros entregues (o resto fica em silêncio) e a época, que muda a cada salto.
    func take(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, count: Int) -> (Int, Int) {
        os_unfair_lock_lock(lock)
        let n = min(count, Int(writeAt - readAt)), at = Int(readAt % Int64(cap)), first = min(n, cap - at), sz = MemoryLayout<Float>.size
        if n > 0 {
            memcpy(l, ringL.p + at, first * sz); memcpy(r, ringR.p + at, first * sz)
            if n > first { memcpy(l + first, ringL.p, (n - first) * sz); memcpy(r + first, ringR.p, (n - first) * sz) }
            readAt += Int64(n)
        }
        let e = epoch
        os_unfair_lock_unlock(lock)
        if n < count { (l + n).update(repeating: 0, count: count - n); (r + n).update(repeating: 0, count: count - n) }
        return (n, e)
    }
}
