<div align="center">

<img src="GCP-Explorer/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="120" alt="Ícone do GCP Explorer">

# GCP Explorer

**Gerenciador de arquivos para iPad, com navegação em duas colunas e visualização nativa de documentos.**

Desenvolvido por **Bruno Albertini** · [Gestão Cultural Pro](https://gestaoculturalpro.com.br)

[Baixar o IPA](https://github.com/cliqueprojeto/GCP-Explorer/releases/latest) · [Ver as telas](#capturas-de-tela) · [Licença](LICENSE)

</div>

## Sobre

O GCP Explorer reúne arquivos locais e atalhos para pastas conectadas pelo app Arquivos. A barra lateral dá acesso ao espaço do aplicativo, às pastas conectadas e às configurações. O painel principal mostra o conteúdo da pasta selecionada.

## Funcionalidades

- **Arquivos e pastas** — navegue, crie pastas, importe itens e compartilhe ou exclua arquivos pelo menu de contexto.
- **Pastas conectadas** — escolha pastas pelo seletor do iPadOS e mantenha atalhos na barra lateral.
- **Prévia de documentos** — abra arquivos compatíveis no Quick Look sem sair do navegador.
- **Acesso pelo sistema** — use o app Arquivos ou o compartilhamento de arquivos do Finder para acessar os documentos do GCP Explorer.
- **Aparência e idioma** — escolha entre cinco temas e use o app em português, inglês ou espanhol.
- **Ecossistema GCP** — a barra lateral reserva espaço para GCP PDF e GCP Fluid Mídia. As integrações estão previstas para versões futuras.

## Capturas de tela

<img src="Screenshots/01-arquivos.png" width="820" alt="Meu Espaço e a barra lateral do GCP Explorer no iPad">

<img src="Screenshots/02-configuracoes.png" width="820" alt="Configurações de aparência, idioma e permissões no iPad">

As capturas podem ser reproduzidas pelo workflow [Capturas do iPad](https://github.com/cliqueprojeto/GCP-Explorer/actions/workflows/capture-ipad.yml).

## Download e instalação

1. Baixe o arquivo `GCP-Explorer-unsigned.ipa` na [página de Releases](https://github.com/cliqueprojeto/GCP-Explorer/releases/latest).
2. No iPad, importe o arquivo pelo **SideStore**. O SideStore assina o IPA durante a instalação.
3. Abra **GCP Explorer** na Tela de Início.

O app requer **iPadOS 17 ou posterior**. Para compilar o projeto, use **Xcode 26.3 ou posterior**.

## Compilação

Abra `GCP-Explorer.xcodeproj` no Xcode, escolha o esquema **GCP-Explorer** e execute no simulador de iPad. Na aba [Actions](https://github.com/cliqueprojeto/GCP-Explorer/actions), o workflow **Build iOS IPA (unsigned)** gera o artefato `GCP-Explorer-unsigned-ipa`. Cada push na `main` executa **Release IPA (unsigned)** e anexa o IPA à página de Releases.

## Licença

Copyright © 2026 Bruno Albertini. Todos os direitos reservados. Consulte os [termos da licença](LICENSE).

**Desenvolvido por Bruno Albertini** · [Gestão Cultural Pro](https://gestaoculturalpro.com.br)
