<div align="center">

<img src="GCP-Explorer/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="120" alt="Ícone do GCP Explorer">

# GCP Explorer

**Arquivos, nuvens, PDFs, digitalização, assinatura e mídia em um só app para iPad. Sem assinatura, sem anúncios e sem conta própria.**

Desenvolvido por **Bruno Albertini** · [Gestão Cultural Pro](https://gestaoculturalpro.com.br)

[Baixar o IPA](https://github.com/cliqueprojeto/GCP-Explorer/releases/latest) · [Instalar](#instalação-pelo-sidestore) · [Licença](#licença)

</div>

## O que ele faz

- **Arquivos:** dois painéis, arrastar e soltar, busca, Lixeira de 30 dias e renomear em lote.
- **Organização visual:** etiquetas com nome e cor, filtro por elas, pastas com cor e ícone próprios e escolha do programa padrão de cada tipo de arquivo.
- **Armazenamento:** gráficos por tipo, mapa do espaço, maiores arquivos e pastas, duplicados e itens sem uso. Mostra quanto cada seleção liberaria.
- **Nuvens e servidores:** Google Drive, OneDrive, Dropbox, WebDAV (Nextcloud, Koofr, pCloud, NAS), FTP e as pastas do app Arquivos, como iCloud Drive, pendrive e SMB.
- **Compactados:** abre ZIP, RAR, 7z, TAR, GZ, ISO e outros; cria ZIP, ZIP com senha e 7z.
- **PDF:** editar o texto e as imagens originais, substituir em todo o documento, anotar, juntar, dividir, compactar, numerar, proteger, reconhecer texto, organizar páginas e converter imagens, Office e Word.
- **Digitalização:** encontra a página sozinha, corrige a perspectiva e aplica filtros. Várias páginas por documento e PDF pesquisável.
- **Assinatura:** banco de assinaturas e rubricas, assinatura digital com certificado A1 (.pfx ou .p12) e conferência de PDFs assinados.
- **Mídia:** visualizador e editor de fotos, player, editor e gravador de áudio, editor de filmes, conversor e músicas.
- **Ferramentas rápidas:** mudam conforme o arquivo escolhido e podem ser fixadas no Início ou ocultadas em Configurações.
- **Assistente opcional:** fica ao lado do arquivo aberto, responde sobre o conteúdo e age no app: busca, organiza, etiqueta e abre ferramentas. Pede confirmação antes de apagar, mover ou enviar. Usa a sua própria chave de IA, inclusive de provedores com plano gratuito.
- **Fora do app:** recebe arquivos por Abrir com e Compartilhar e oferece ações no app Atalhos.

<p align="center">
<img src="Screenshots/01-inicio.png" width="31%" alt="Início com ferramentas rápidas"> <img src="Screenshots/02-arquivos.png" width="31%" alt="Arquivos em dois painéis"> <img src="Screenshots/03-ferramentas.png" width="31%" alt="Todas as ferramentas">
<br><img src="Screenshots/04-pdf.png" width="31%" alt="Editor de PDF"> <img src="Screenshots/05-compartilhar.png" width="31%" alt="Ações rápidas ao receber um arquivo"> <img src="Screenshots/06-contas.png" width="31%" alt="Nuvens e servidores">
<br><img src="Screenshots/07-armazenamento.png" width="47%" alt="Análise de armazenamento"> <img src="Screenshots/08-editar-pdf.png" width="47%" alt="Edição de PDF com o assistente ao lado">
</p>

## Instalação pelo SideStore

1. Baixe o IPA na [página de Releases](https://github.com/cliqueprojeto/GCP-Explorer/releases/latest).
2. No SideStore, abra **My Apps**, toque em **+** e escolha o arquivo.
3. Abra o **GCP Explorer** e libere os acessos na tela de boas-vindas.

A conta Apple gratuita permite **três apps instalados por sideload**, contando o próprio SideStore. Se a instalação falhar com aviso de limite, remova um deles. O GCP Explorer já traz os recursos do GCP-Fluid Mídia; exporte a biblioteca antes de remover o outro app.

Requer iPadOS 17 ou posterior.

## Limites conhecidos

- RAR e 7z **com senha** não abrem. Arquivos RAR não podem ser criados.
- FTP não usa criptografia: prefira na sua rede. SFTP não está disponível.
- Google Drive, OneDrive e Dropbox pedem um cadastro gratuito de aplicativo, uma única vez. O app mostra o passo a passo.
- A assinatura digital usa certificado A1, sem carimbo de tempo de terceiros. Confira a validade no [validador do ITI](https://validar.iti.gov.br).
- Páginas digitalizadas são imagens: o texto delas não pode ser editado, só reconhecido. PDFs com senha precisam ser liberados antes. Alterações em um PDF assinado vão para uma cópia, sem a assinatura digital válida.
- O iPadOS não deixa um app medir nem apagar outros programas.

## Compilação

Abra `GCP-Explorer.xcodeproj` no Xcode 26.3 ou posterior e execute o esquema **GCP-Explorer** em um simulador de iPad. O workflow **Build iOS IPA (unsigned)** gera o IPA sem assinatura; cada push na `main` publica uma nova versão.

## Licença

Copyright © 2026 Bruno Albertini. Consulte os [termos da licença](LICENSE). O módulo de mídia vem do [GCP-Fluid Mídia](https://github.com/cliqueprojeto/GCP-Fluid-Midia), do mesmo autor, sob GPL-3.0.
