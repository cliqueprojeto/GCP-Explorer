import CoreImage
import SwiftUI

/// Estado editável de uma foto. Não destrutivo: `state` é tudo o que se salva; o original nunca muda.
/// Dono: módulo Photo/Develop. O módulo Photo/Create usa `state.layers`, `selectedLayer`, `commit` e `canvas`.
struct PhotoState: Codable, Equatable {
    var develop = DevelopSettings()
    var layers: [PhotoLayer] = []
}

@MainActor
final class PhotoDocument: ObservableObject {
    let item: MediaItem?
    let name: String
    let sourceURL: URL
    @Published var state = PhotoState()
    @Published var selectedLayer: UUID?
    /// Tamanho em pixels da imagem já cortada/girada; coordenadas das camadas são normalizadas (0…1) sobre ele.
    @Published var canvasSize: CGSize = .zero
    @Published private(set) var history: [PhotoState] = []
    @Published private(set) var future: [PhotoState] = []
    private var gestureStart: PhotoState?

    init(item: MediaItem?, url: URL, name: String) {
        self.item = item; sourceURL = url; self.name = name
    }
    var dirty: Bool { state != PhotoState() }

    /// Alteração única com desfazer.
    func commit(_ change: (inout PhotoState) -> Void) {
        let before = state
        change(&state)
        if before != state { push(before) }
    }
    /// Gestos contínuos: begin → alterações livres em `state` → end (vira um único passo de desfazer).
    func beginGesture() { if gestureStart == nil { gestureStart = state } }
    func endGesture() {
        if let g = gestureStart, g != state { push(g) }
        gestureStart = nil
    }
    private func push(_ s: PhotoState) {
        history.append(s)
        if history.count > 60 { history.removeFirst() }
        future = []
    }
    func undo() { guard let s = history.popLast() else { return }; future.append(state); state = s }
    func redo() { guard let s = future.popLast() else { return }; history.append(state); state = s }
}
