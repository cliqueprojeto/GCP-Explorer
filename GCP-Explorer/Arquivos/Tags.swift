import SwiftUI

/// Etiqueta com cor e nome livres, como no macOS. Um item pode ter várias.
struct FileTag: Codable, Hashable, Identifiable {
    var id: String, name: String, hex: UInt32
    var color: Color { Color(hex: hex) }
    /// Nome mostrado: os originais são traduzidos; os do usuário aparecem como foram escritos.
    var title: String { L(name) }
    static let standard: [FileTag] = [
        FileTag(id: "red", name: "Urgente", hex: 0xff5a52), FileTag(id: "orange", name: "Pendente", hex: 0xff9f0a), FileTag(id: "yellow", name: "Em revisão", hex: 0xf2c230),
        FileTag(id: "green", name: "Aprovado", hex: 0x34c759), FileTag(id: "blue", name: "Referência", hex: 0x3f8cff), FileTag(id: "purple", name: "Pessoal", hex: 0xaf6cf5), FileTag(id: "gray", name: "Arquivado", hex: 0x8a93a6),
    ]
    static let palette: [UInt32] = [0xff5a52, 0xff9f0a, 0xf2c230, 0xa3c93c, 0x34c759, 0x34c7a0, 0x35b8e0, 0x3f8cff, 0x5b5fe0, 0xaf6cf5, 0xf25c9a, 0xa9744f, 0x8a93a6, 0x30343f]
    /// Os menus do sistema só mantêm a cor em imagens já pintadas.
    @MainActor static func dot(_ hex: UInt32, _ symbol: String = "circle.fill") -> Image { Image(uiImage: (UIImage(systemName: symbol) ?? UIImage()).withTintColor(UIColor(Color(hex: hex)), renderingMode: .alwaysOriginal)) }
}
extension Color {
    /// 0xRRGGBB, sem transparência.
    var hex: UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0; UIColor(self).getRed(&r, green: &g, blue: &b, alpha: nil)
        func c(_ v: CGFloat) -> UInt32 { UInt32(min(255, max(0, (v * 255).rounded()))) }
        return c(r) << 16 | c(g) << 8 | c(b)
    }
}

/// Bolinhas sobrepostas, como no Finder.
struct TagDots: View {
    let tags: [FileTag]; var size: CGFloat = 9
    @Environment(\.palette) private var p
    var body: some View {
        if !tags.isEmpty {
            HStack(spacing: -size * 0.35) { ForEach(tags.prefix(3)) { Circle().fill($0.color).frame(width: size, height: size).overlay(Circle().stroke(p.background, lineWidth: 1)) } }
                .accessibilityElement().accessibilityLabel(tags.map(\.title).joined(separator: ", "))
        }
    }
}

/// Marcar e desmarcar etiquetas em um ou mais itens.
struct TagMenu: View {
    let files: [FileEntry]
    @ObservedObject private var places = Places.shared
    var body: some View {
        Menu("Etiquetas", systemImage: "tag") {
            ForEach(places.tagList) { t in
                Button { places.toggle(t.id, files) } label: { Label { Text(verbatim: t.title) } icon: { FileTag.dot(t.hex, places.all(files, have: t.id) ? "checkmark.circle.fill" : "circle.fill") } }
            }
            Divider()
            Button("Tirar etiquetas", systemImage: "xmark") { places.clearTags(files) }
            Button("Editar etiquetas…", systemImage: "slider.horizontal.3") { Explorer.shared.sheet = .tags }
        }
    }
}

/// Faixa de filtro com as etiquetas usadas na pasta aberta.
struct TagFilterBar: View {
    @ObservedObject var pane: Pane
    @ObservedObject private var places = Places.shared
    @Environment(\.palette) private var p
    var body: some View {
        let ids = Set(pane.entries.flatMap { places.tags[$0.id] ?? [] }), used = places.tagList.filter { ids.contains($0.id) || pane.tagFilter.contains($0.id) }
        if !used.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(used) { t in
                        let on = pane.tagFilter.contains(t.id)
                        Button { withAnimation(.snappy) { if on { pane.tagFilter.remove(t.id) } else { pane.tagFilter.insert(t.id) } } } label: {
                            HStack(spacing: 6) { Circle().fill(t.color).frame(width: 10, height: 10); Text(verbatim: t.title).font(.caption.weight(on ? .semibold : .medium)).lineLimit(1); if on { Image(systemName: "xmark").font(.caption2.bold()).foregroundStyle(p.dim) } }
                                .padding(.horizontal, 11).frame(height: 30).background(on ? t.color.opacity(0.22) : p.surface, in: Capsule()).overlay(Capsule().stroke(on ? t.color : .clear, lineWidth: 1.5)).contentShape(Capsule())
                        }.buttonStyle(.plain).hoverEffect(.highlight).accessibilityLabel(L("Filtrar por {0}", t.title)).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }.padding(.vertical, 1)
            }
        }
    }
}

/// Criar, renomear, recolorir, ordenar e excluir etiquetas.
struct TagEditor: View {
    var close: (() -> Void)?
    @ObservedObject private var places = Places.shared
    @State private var removing: FileTag?
    @FocusState private var focus: String?
    @Environment(\.palette) private var p
    var body: some View {
        List {
            Section {
                ForEach(places.tagList) { t in
                    HStack(spacing: 14) {
                        Menu {
                            ForEach(FileTag.palette, id: \.self) { h in Button { places.recolor(t.id, h) } label: { Label { Text(verbatim: ColorNames.of(h)) } icon: { FileTag.dot(h, t.hex == h ? "checkmark.circle.fill" : "circle.fill") } } }
                        } label: { Circle().fill(t.color).frame(width: 26, height: 26).padding(8).contentShape(Rectangle()) }.accessibilityLabel(L("Cor de {0}", t.title))
                        TextField("Nome da etiqueta", text: Binding(get: { t.title }, set: { places.rename(t.id, $0) })).focused($focus, equals: t.id).submitLabel(.done)
                        ColorPicker("Outra cor", selection: Binding(get: { t.color }, set: { places.recolor(t.id, $0.hex) }), supportsOpacity: false).labelsHidden()
                        Text(verbatim: "\(places.count(t.id))").font(.caption.monospacedDigit()).foregroundStyle(p.dim).frame(minWidth: 22)
                        Button("Excluir", systemImage: "trash", role: .destructive) { if places.count(t.id) == 0 { places.removeTag(t.id) } else { removing = t } }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }.listRowBackground(p.surface)
                }.onMove { places.moveTags($0, $1) }
                Button("Nova etiqueta", systemImage: "plus") { focus = places.addTag() }.listRowBackground(p.surface)
            } footer: { Text("Toque na bolinha para trocar a cor e no nome para renomear. Segure e arraste para mudar a ordem.") }
            Section { Button("Voltar às etiquetas originais") { places.resetTags() }.listRowBackground(p.surface) } footer: { Text("Traz de volta os nomes e cores do app. As etiquetas que você criou continuam.") }
        }.gcpForm().navigationTitle("Etiquetas").navigationBarTitleDisplayMode(.inline)
            .toolbar { if let close { ToolbarItem(placement: .confirmationAction) { Button("Concluir", action: close) } } }
            .confirmationDialog(L("Excluir a etiqueta “{0}”? Os arquivos continuam.", removing?.title ?? ""), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { t in Button("Excluir", role: .destructive) { places.removeTag(t.id) } }
    }
}
enum ColorNames {
    static func of(_ h: UInt32) -> String {
        let n = ["Vermelho", "Laranja", "Amarelo", "Verde-limão", "Verde", "Turquesa", "Azul-claro", "Azul", "Índigo", "Roxo", "Rosa", "Marrom", "Cinza", "Grafite"]
        return FileTag.palette.firstIndex(of: h).map { L(n[$0]) } ?? L("Cor")
    }
}

// MARK: Pastas personalizadas

/// Cor e desenho escolhidos para uma pasta.
struct FolderLook: Codable, Hashable { var hex: UInt32?, symbol: String?; var plain: Bool { hex == nil && symbol == nil } }

struct FolderArt: View {
    var color: Color, symbol: String?, size: CGFloat
    var body: some View {
        Image(systemName: "folder.fill").resizable().scaledToFit().foregroundStyle(LinearGradient(colors: [color.opacity(0.75), color], startPoint: .top, endPoint: .bottom)).padding(size * 0.08)
            .overlay {
                if let symbol, size >= 22 {
                    Group { if symbol.hasPrefix("e:") { Text(verbatim: String(symbol.dropFirst(2))).font(.system(size: size * 0.32)) } else { Image(systemName: symbol).font(.system(size: size * 0.27, weight: .semibold)).foregroundStyle(.white).shadow(color: .black.opacity(0.22), radius: size * 0.012, y: size * 0.01) } }
                        .frame(width: size * 0.56, height: size * 0.42).offset(y: size * 0.075)
                }
            }.frame(width: size, height: size)
    }
}

struct FolderLookSheet: View {
    let folders: [FileEntry]
    @ObservedObject private var places = Places.shared
    @State private var look = FolderLook()
    @State private var query = ""
    @State private var emoji = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    /// Grupos do banco: nome, ícones e palavras de busca.
    static let bank: [(String, [(String, String)])] = [
        ("Trabalho", [("briefcase.fill", "maleta trabalho"), ("building.2.fill", "empresa prédio"), ("building.columns.fill", "instituição banco governo"), ("signature", "assinatura contrato"), ("doc.text.fill", "documento"), ("checkmark.seal.fill", "aprovado certificado"), ("calendar", "agenda calendário"), ("clock.fill", "prazo relógio"), ("flag.fill", "bandeira meta"), ("target", "alvo objetivo"), ("chart.bar.fill", "gráfico relatório"), ("chart.pie.fill", "gráfico pizza"), ("person.2.fill", "equipe pessoas"), ("person.crop.circle.fill", "cliente pessoa"), ("envelope.fill", "e-mail carta"), ("phone.fill", "telefone"), ("printer.fill", "impressora"), ("paperclip", "anexo clipe"), ("archivebox.fill", "arquivo caixa"), ("tray.full.fill", "entrada bandeja")]),
        ("Dinheiro", [("dollarsign.circle.fill", "dinheiro orçamento"), ("creditcard.fill", "cartão"), ("banknote.fill", "nota dinheiro"), ("cart.fill", "compras carrinho"), ("bag.fill", "sacola loja"), ("receipt.fill", "nota fiscal recibo"), ("percent", "imposto desconto"), ("scalemass.fill", "balança jurídico lei")]),
        ("Cultura e mídia", [("theatermasks.fill", "teatro cultura máscaras"), ("music.note", "música"), ("guitars.fill", "guitarra violão"), ("pianokeys", "piano"), ("music.mic", "microfone show"), ("headphones", "fone áudio"), ("film.fill", "filme cinema"), ("video.fill", "vídeo"), ("camera.fill", "câmera foto"), ("photo.fill", "foto imagem"), ("paintpalette.fill", "arte pintura"), ("paintbrush.fill", "pincel"), ("book.fill", "livro"), ("books.vertical.fill", "biblioteca livros"), ("newspaper.fill", "jornal notícia"), ("ticket.fill", "ingresso evento"), ("megaphone.fill", "divulgação marketing"), ("tv.fill", "tv"), ("radio.fill", "rádio"), ("party.popper.fill", "festa")]),
        ("Estudo e ideias", [("graduationcap.fill", "escola formatura curso"), ("pencil", "lápis escrever"), ("lightbulb.fill", "ideia lâmpada"), ("brain.head.profile", "cérebro"), ("globe", "mundo web"), ("atom", "ciência átomo"), ("function", "matemática"), ("character.book.closed.fill", "idioma dicionário"), ("backpack.fill", "mochila"), ("puzzlepiece.fill", "peça extensão")]),
        ("Casa e vida", [("house.fill", "casa"), ("heart.fill", "coração amor saúde"), ("cross.case.fill", "saúde médico"), ("figure.2.and.child.holdinghands", "família filhos"), ("pawprint.fill", "animal pet"), ("leaf.fill", "folha natureza"), ("tree.fill", "árvore"), ("fork.knife", "comida receita"), ("cup.and.saucer.fill", "café"), ("gift.fill", "presente"), ("star.fill", "estrela favorito"), ("bolt.fill", "raio energia"), ("sun.max.fill", "sol"), ("moon.fill", "lua noite"), ("dumbbell.fill", "academia treino"), ("soccerball", "futebol esporte"), ("gamecontroller.fill", "jogo"), ("bed.double.fill", "cama hotel")]),
        ("Viagem", [("airplane", "avião viagem"), ("car.fill", "carro"), ("bus.fill", "ônibus"), ("bicycle", "bicicleta"), ("ferry.fill", "barco"), ("map.fill", "mapa"), ("mappin.and.ellipse", "local lugar"), ("suitcase.fill", "mala"), ("tent.fill", "barraca"), ("beach.umbrella.fill", "praia férias")]),
        ("Técnico", [("gearshape.fill", "ajustes engrenagem"), ("hammer.fill", "martelo obra"), ("wrench.and.screwdriver.fill", "ferramentas"), ("chevron.left.forwardslash.chevron.right", "código programação"), ("terminal.fill", "terminal"), ("cpu.fill", "chip"), ("desktopcomputer", "computador"), ("ipad", "ipad tablet"), ("externaldrive.fill", "disco hd"), ("cloud.fill", "nuvem"), ("arrow.down.circle.fill", "baixar downloads"), ("lock.fill", "cadeado senha privado"), ("key.fill", "chave"), ("shield.fill", "escudo segurança"), ("trash.fill", "lixo"), ("tag.fill", "etiqueta"), ("bookmark.fill", "marcador"), ("bell.fill", "aviso sino"), ("exclamationmark.triangle.fill", "atenção"), ("questionmark.circle.fill", "ajuda dúvida")]),
    ]
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(spacing: 8) { FolderArt(color: look.hex.map { Color(hex: $0) } ?? base, symbol: look.symbol, size: 150); Text(folders.count == 1 ? folders[0].name : L("{0} itens", folders.count)).font(.headline).lineLimit(1) }.frame(maxWidth: .infinity)
                    title("Cor")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 8) {
                        swatch(nil); ForEach(FileTag.palette, id: \.self) { swatch($0) }
                        ColorPicker("Outra cor", selection: Binding(get: { look.hex.map { Color(hex: $0) } ?? base }, set: { look.hex = $0.hex }), supportsOpacity: false).labelsHidden().frame(width: 44, height: 44)
                    }
                    title("Ícone")
                    HStack(spacing: 10) {
                        HStack { Image(systemName: "magnifyingglass").foregroundStyle(p.dim); TextField("Buscar ícone", text: $query).autocorrectionDisabled() }.padding(.horizontal, 12).frame(height: 42).background(p.surface, in: RoundedRectangle(cornerRadius: 12))
                        TextField("Emoji", text: $emoji).multilineTextAlignment(.center).frame(width: 90, height: 42).background(p.surface, in: RoundedRectangle(cornerRadius: 12))
                            .onChange(of: emoji) { if let c = emoji.last { if String(c) != emoji { emoji = String(c) }; if c.unicodeScalars.first?.properties.isEmoji == true, !c.isASCII { look.symbol = "e:" + String(c) } else { emoji = "" } } }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) { icon(nil) }
                    ForEach(Self.bank, id: \.0) { g in
                        let l = g.1.filter { query.isEmpty || $0.1.localizedStandardContains(query) || L(g.0).localizedStandardContains(query) || $0.0.localizedStandardContains(query) }
                        if !l.isEmpty { VStack(alignment: .leading, spacing: 8) { Text(L(g.0)).font(.subheadline.weight(.semibold)).foregroundStyle(p.dim); LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) { ForEach(l, id: \.0) { icon($0.0, $0.1) } } } }
                    }
                }.padding(22)
            }.background(p.background).navigationTitle("Personalizar pasta").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Button("Restaurar") { look = FolderLook(); emoji = "" }.disabled(look.plain) }
                    ToolbarItem(placement: .confirmationAction) { Button("Salvar") { places.setLook(folders, look); dismiss() }.bold() }
                }
        }.onAppear { if let f = folders.first { look = places.looks[f.id] ?? FolderLook(); if let s = look.symbol, s.hasPrefix("e:") { emoji = String(s.dropFirst(2)) } } }
    }
    private var base: Color { folders.first.map { places.folderColor($0.id, custom: false) } ?? FileKind.folder.color }
    private func title(_ t: String) -> some View { Text(L(t)).font(.title3.bold()) }
    private func swatch(_ h: UInt32?) -> some View {
        Button { look.hex = h } label: { ZStack { Circle().fill(h.map { Color(hex: $0) } ?? base); if h == nil { Image(systemName: "arrow.uturn.backward").font(.caption.bold()).foregroundStyle(.white) } }.frame(width: 34, height: 34).padding(5).overlay(Circle().stroke(p.accent, lineWidth: look.hex == h ? 3 : 0)) }
            .buttonStyle(.plain).accessibilityLabel(h.map(ColorNames.of) ?? L("Cor padrão")).accessibilityAddTraits(look.hex == h ? .isSelected : [])
    }
    private func icon(_ s: String?, _ words: String = "") -> some View {
        let on = look.symbol == s
        return Button { look.symbol = s; emoji = "" } label: { Image(systemName: s ?? "nosign").font(.title3).foregroundStyle(on ? p.background : s == nil ? p.dim : p.text).frame(maxWidth: .infinity, minHeight: 50).background(on ? p.accent : p.surface, in: RoundedRectangle(cornerRadius: 13)) }
            .buttonStyle(PressStyle()).accessibilityLabel(s == nil ? L("Sem ícone") : String(words.split(separator: " ").first ?? "")).accessibilityAddTraits(on ? .isSelected : [])
    }
}
