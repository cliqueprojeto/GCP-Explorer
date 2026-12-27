import SwiftUI
import UIKit

/// Deslizante do app: valor numérico editável, toque duplo redefine, e arrasto que só
/// começa na horizontal (rolar a tela não muda o valor, como no Android).
struct AdjustSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100
    var step: Double = 1
    var neutral: Double = 0
    var format: ((Double) -> String)? = nil
    var onEditing: (Bool) -> Void = { _ in }
    @Environment(\.palette) private var palette
    @State private var typing = false
    @State private var text = ""
    @State private var start: Double?
    @State private var blocked = false

    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = -100...100, step: Double = 1, neutral: Double = 0,
         format: ((Double) -> String)? = nil, onEditing: @escaping (Bool) -> Void = { _ in }) {
        self.title = title; _value = value; self.range = range; self.step = step; self.neutral = neutral
        self.format = format; self.onEditing = onEditing
    }

    private var shown: String {
        if let format { return format(value) }
        let n = step >= 1 ? String(Int(value.rounded())) : String(format: step >= 0.1 ? "%.1f" : "%.2f", value)
        return range.lowerBound < 0 && value > 0 ? "+" + n : n
    }
    private func snap(_ v: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, (v / step).rounded() * step))
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(L(title)).font(.subheadline)
                Spacer()
                Button(shown) { text = step >= 1 ? String(Int(value.rounded())) : String(value); typing = true }
                    .font(.subheadline.monospacedDigit()).foregroundStyle(palette.dim)
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Digitar valor"))
            }
            GeometryReader { geo in
                let w = max(1, geo.size.width - 26)
                let span = range.upperBound - range.lowerBound
                let x = CGFloat((min(range.upperBound, max(range.lowerBound, value)) - range.lowerBound) / span) * w
                let zero = CGFloat((min(range.upperBound, max(range.lowerBound, neutral)) - range.lowerBound) / span) * w
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.text.opacity(0.15)).frame(height: 4).padding(.horizontal, 13)
                    Capsule().fill(palette.accent).frame(width: abs(x - zero), height: 4).offset(x: min(x, zero) + 13)
                    Circle().fill(.white).overlay(Circle().stroke(palette.accent, lineWidth: 2))
                        .frame(width: 26, height: 26).offset(x: x).shadow(radius: 1.5, y: 1)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { onEditing(true); value = neutral; onEditing(false) }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { g in
                            if blocked { return }
                            if start == nil {
                                guard abs(g.translation.width) > abs(g.translation.height) else { blocked = true; return }
                                start = value - Double(g.translation.width / w) * span
                                onEditing(true)
                            }
                            value = snap((start ?? value) + Double(g.translation.width / w) * span)
                        }
                        .onEnded { _ in
                            if start != nil { onEditing(false) }
                            start = nil; blocked = false
                        }
                )
            }
            .frame(height: 32)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L(title)))
        .accessibilityValue(Text(shown))
        .accessibilityAdjustableAction { d in
            onEditing(true)
            value = snap(value + (d == .increment ? 1 : -1) * max(step, (range.upperBound - range.lowerBound) / 40))
            onEditing(false)
        }
        .accessibilityAction(named: Text("Digitar valor")) { text = shown; typing = true }
        .alert(L(title), isPresented: $typing) {
            TextField("Valor", text: $text).keyboardType(.numbersAndPunctuation)
            Button("OK") {
                if let v = Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "+", with: "")) {
                    onEditing(true); value = min(range.upperBound, max(range.lowerBound, v)); onEditing(false)
                }
            }
            Button("Redefinir") { onEditing(true); value = neutral; onEditing(false) }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

/// Seção recolhível dos painéis; abre expandida por padrão.
struct PanelSection<Content: View>: View {
    let title: String
    @State private var open: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.palette) private var palette
    init(_ title: String, open: Bool = true, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; _open = State(initialValue: open); self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.snappy(duration: 0.2)) { open.toggle() } } label: {
                HStack {
                    Text(L(title).uppercased()).font(.caption.weight(.semibold)).tracking(1.2).foregroundStyle(palette.dim)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(palette.accent).rotationEffect(.degrees(open ? 90 : 0))
                }.contentShape(Rectangle()).frame(minHeight: 32)
            }.buttonStyle(.plain)
            if open { content() }
            Divider().overlay(palette.text.opacity(0.1))
        }
    }
}

struct GCPButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.palette) private var p
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 12).frame(minHeight: 40)
            .foregroundStyle(primary ? p.background : p.text)
            .background(primary ? p.accent : p.surface, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(p.text.opacity(primary ? 0 : 0.14)))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}
extension ButtonStyle where Self == GCPButtonStyle {
    static var gcp: GCPButtonStyle { .init() }
    static var gcpPrimary: GCPButtonStyle { .init(primary: true) }
}

/// Grade de escolhas (filtros, molduras, formatos…).
struct ChoiceChips<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    @Environment(\.palette) private var p
    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(options, id: \.0) { value, label in
                        Button { selection = value } label: {
                            Text(L(label)).font(.subheadline.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 36)
                                .foregroundStyle(selection == value ? p.background : p.text)
                                .background(selection == value ? p.accent : p.surface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection == value ? .isSelected : [])
                    }
                }
            }
            .onAppear { reader.scrollTo(selection) }
            .onChange(of: selection) { withAnimation { reader.scrollTo(selection) } }
        }
    }
}

/// Tarefas demoradas: mostra progresso e permite cancelar. Uma por janela.
@MainActor
final class Busy: ObservableObject {
    static let shared = Busy()
    @Published private(set) var title: String?
    @Published var progress: Double?
    @Published var toast: String?
    private var task: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    /// Executa `work`; erros viram alerta (exceto cancelamento). Chame `Busy.shared.progress = 0…1`.
    func run(_ title: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { say(L("Aguarde a tarefa atual terminar.")); return }
        self.title = title; progress = nil
        task = Task {
            do { try await work() }
            catch is CancellationError {}
            catch { if !Task.isCancelled { MediaLibrary.shared.error = error.localizedDescription } }
            self.title = nil; self.progress = nil; self.task = nil
        }
    }
    func cancel() { task?.cancel() }
    func say(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { toast = nil }
        }
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

struct BusyOverlay: ViewModifier {
    @ObservedObject var busy = Busy.shared
    @Environment(\.palette) private var p
    func body(content: Content) -> some View {
        content.overlay {
            if let title = busy.title {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 14) {
                        if let v = busy.progress { ProgressView(value: min(1, max(0, v))).frame(width: 220) } else { ProgressView() }
                        Text(L(title)).font(.subheadline)
                        Button("Cancelar") { busy.cancel() }.buttonStyle(.gcp)
                    }
                    .padding(22).background(p.surface, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = busy.toast {
                Text(toast).font(.subheadline.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(p.surface, in: Capsule()).shadow(radius: 6).padding(.bottom, 70).padding(.horizontal)
                    .transition(.opacity).onTapGesture { busy.toast = nil }
            }
        }
    }
}
extension View {
    /// Usar em telas cheias/folhas que disparam Busy.shared.run.
    func busyOverlay() -> some View { modifier(BusyOverlay()) }
}

/// Folha de compartilhamento do sistema.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_: UIActivityViewController, context: Context) {}
}
struct SharePayload: Identifiable { let id = UUID(); let urls: [URL] }
