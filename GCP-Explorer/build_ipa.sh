#!/bin/bash
set -euo pipefail

SCHEME="GCP-Explorer"    # Ajuste se o nome do Scheme for diferente
CONFIGURATION="Release"
ARCHIVE_PATH="build/GCP-Explorer.xcarchive"
EXPORT_PATH="build/export"
EXPORT_OPTIONS_PLIST="ExportOptions.plist"
TEAM_ID=${TEAM_ID:-""}   # Ex.: TEAM_ID=ABCDE12345

# Limpa diretórios
rm -rf build || true
mkdir -p build

# Detecta workspace/projeto
PROJECT_FILE=$(ls | grep -E "\.xcodeproj$" | head -n1 || true)
WORKSPACE_FILE=$(ls | grep -E "\.xcworkspace$" | head -n1 || true)

XCODEBUILD_COMMON=(
  -scheme "$SCHEME"
  -configuration "$CONFIGURATION"
  -archivePath "$ARCHIVE_PATH"
  -allowProvisioningUpdates
)

if [[ -n "$TEAM_ID" ]]; then
  XCODEBUILD_COMMON+=(DEVELOPMENT_TEAM="$TEAM_ID")
fi

if [[ -n "$WORKSPACE_FILE" ]]; then
  echo "Usando workspace: $WORKSPACE_FILE"
  xcodebuild -workspace "$WORKSPACE_FILE" "${XCODEBUILD_COMMON[@]}" archive CODE_SIGN_STYLE="Automatic"
else
  echo "Usando projeto: $PROJECT_FILE"
  xcodebuild -project "$PROJECT_FILE" "${XCODEBUILD_COMMON[@]}" archive CODE_SIGN_STYLE="Automatic"
fi

echo "Exportando IPA..."
xcodebuild -exportArchive -archivePath "$ARCHIVE_PATH" -exportOptionsPlist "$EXPORT_OPTIONS_PLIST" -exportPath "$EXPORT_PATH" -allowProvisioningUpdates

IPA_PATH=$(ls "$EXPORT_PATH"/*.ipa | head -n1)
echo "IPA gerado em: $IPA_PATH"
