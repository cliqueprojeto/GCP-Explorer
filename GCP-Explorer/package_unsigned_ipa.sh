#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
archive_path="${1:-$project_dir/build/GCP-Explorer.xcarchive}"
ipa_path="${2:-$project_dir/build/GCP-Explorer-unsigned.ipa}"

shopt -s nullglob
apps=("$archive_path"/Products/Applications/*.app)
if [[ "${#apps[@]}" -ne 1 || ! -d "${apps[0]:-}" ]]; then
  printf 'Esperava um único aplicativo no archive: %s\n' "$archive_path" >&2
  exit 1
fi

mkdir -p "$(dirname -- "$ipa_path")"
ipa_dir="$(cd -- "$(dirname -- "$ipa_path")" && pwd)"
ipa_name="$(basename -- "$ipa_path")"
staging_dir="$(mktemp -d "$ipa_dir/.gcp-explorer-ipa.XXXXXX")"
trap 'rm -rf -- "$staging_dir"' EXIT
mkdir "$staging_dir/Payload"
/usr/bin/ditto "${apps[0]}" "$staging_dir/Payload/$(basename -- "${apps[0]}")"

(cd "$staging_dir" && /usr/bin/zip -qry "$ipa_name" Payload)
/usr/bin/unzip -tq "$staging_dir/$ipa_name"
/bin/mv -f -- "$staging_dir/$ipa_name" "$ipa_dir/$ipa_name"
printf 'IPA gerado: %s/%s\n' "$ipa_dir" "$ipa_name"
