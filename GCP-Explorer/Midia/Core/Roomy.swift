import SwiftUI

private struct RoomyKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Há largura de verdade para duas colunas? Depende do espaço da tela, não do tipo de aparelho.
    var roomy: Bool { get { self[RoomyKey.self] } set { self[RoomyKey.self] = newValue } }
}
private struct RoomyReader: ViewModifier {
    @Environment(\.horizontalSizeClass) private var size
    func body(content: Content) -> some View {
        GeometryReader { geo in
            content.environment(\.roomy, size == .regular && geo.size.width >= Roomy.width).frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
enum Roomy { static let width: CGFloat = 900 }
extension View {
    /// Mede a página e informa `roomy` às telas de dentro.
    func roomy() -> some View { modifier(RoomyReader()) }
    /// Coluna única com largura de leitura, centralizada.
    func readable(_ width: CGFloat = 760) -> some View { frame(maxWidth: width).frame(maxWidth: .infinity) }
}
