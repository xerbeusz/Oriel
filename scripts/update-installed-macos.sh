#!/bin/bash
# Oriel: verified source update, incremental build and replacement of one selected app.
set -euo pipefail

oriel_commit='' oriel_tree='' oriel_sha256=''
oriel_tmp='' oriel_stage='' oriel_backup_dir='' oriel_old='' oriel_target='' oriel_log=''
oriel_python="${ORIEL_PYTHON:-python3}"
oriel_candidate_identity=''
oriel_installed=0

oriel_identity() { "$oriel_python" -c 'import os,sys; s=os.lstat(sys.argv[1]); print(str(s.st_dev)+":"+str(s.st_ino))' "$1"; }
oriel_rename() { "$oriel_python" -c 'import os,sys; os.rename(sys.argv[1], sys.argv[2])' "$1" "$2"; }

oriel_cleanup() {
  local result=$? keep_stage=0
  trap - EXIT INT TERM
  set +e
  if [[ -n "$oriel_old" && -d "$oriel_old" && "$oriel_installed" == 0 ]]; then
    if [[ -e "$oriel_target" || -L "$oriel_target" ]]; then
      if [[ -n "$oriel_candidate_identity" && "$(oriel_identity "$oriel_target" 2>/dev/null)" == "$oriel_candidate_identity" ]]; then
        oriel_rename "$oriel_target" "$oriel_stage/rejected-candidate.app" || keep_stage=1
      else
        keep_stage=1
      fi
    fi
    if [[ ! -e "$oriel_target" && ! -L "$oriel_target" ]]; then
      if oriel_rename "$oriel_old" "$oriel_target"; then
        printf '%s\n' 'Przywrócono poprzednią aplikację.' >&2
      else
        keep_stage=1
      fi
    else
      keep_stage=1
    fi
    if [[ "$keep_stage" == 1 ]]; then
      printf 'Nie udało się dokończyć przywracania. Zachowana kopia: %s\n' "$oriel_old" >&2
      result=1
    fi
  fi
  if [[ -n "$oriel_stage" && "$keep_stage" == 0 ]]; then /bin/rm -rf -- "$oriel_stage"; fi
  if [[ -n "$oriel_backup_dir" ]]; then /bin/rmdir "$oriel_backup_dir" 2>/dev/null || true; fi
  if [[ -n "$oriel_tmp" ]]; then /bin/rm -rf -- "$oriel_tmp"; fi
  if [[ "$result" != 0 && -n "$oriel_log" ]]; then printf 'Log aktualizacji: %s\n' "$oriel_log" >&2; fi
  exit "$result"
}
trap oriel_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

oriel_require_closed() {
  if /usr/bin/pgrep -x oriel-browser >/dev/null 2>&1; then
    printf '%s\n' 'Zamknij wszystkie okna i procesy Oriela, a następnie uruchom aktualizację ponownie.' >&2
    return 1
  fi
}

oriel_check_signature() { /usr/bin/codesign --verify --deep --strict "$1"; }

oriel_replace_bundle() {
  oriel_rename "$oriel_target" "$oriel_old"
  oriel_rename "$oriel_stage/ready.app" "$oriel_target"
  oriel_check_signature "$oriel_target"
  oriel_installed=1
}

oriel_main() {
  if [[ $# != 3 ]]; then
    printf '%s\n' 'Użycie: bash update-installed-macos.sh COMMIT TREE UPDATER_SHA256' >&2
    return 2
  fi
  oriel_commit="$1" oriel_tree="$2" oriel_sha256="$3"
  if [[ ! "$oriel_commit" =~ ^[0-9a-f]{40}$ || ! "$oriel_tree" =~ ^[0-9a-f]{40}$ || ! "$oriel_sha256" =~ ^[0-9a-f]{64}$ ]]; then
    printf '%s\n' 'Wymagany jest pełny commit, Git tree i SHA-256 aktualizatora z instrukcji dla tej wersji.' >&2
    return 2
  fi
  [[ "$(/usr/bin/uname -s)" == Darwin ]] || { printf '%s\n' 'Ten skrypt wymaga macOS.' >&2; return 1; }
  oriel_require_closed
  local oriel_root oriel_parent oriel_new oriel_bundle_id oriel_target_identity
  command -v "$oriel_python" >/dev/null || { printf '%s\n' 'Nie znaleziono Pythona 3.11 lub nowszego.' >&2; return 1; }
  command -v python3 >/dev/null || { printf '%s\n' 'Polecenie python3 jest wymagane również przez kompilator.' >&2; return 1; }
  oriel_root="$(/usr/bin/osascript -e 'POSIX path of (choose folder with prompt "Wybierz obecny folder źródeł Oriel — z Cargo.toml oraz folderami qml i scripts.")')"
  oriel_target="$(/usr/bin/osascript -e 'POSIX path of (choose file with prompt "Wybierz używaną aplikację Oriel Browser.app, którą chcesz zaktualizować." of type {"com.apple.application-bundle"})')"
  oriel_target="${oriel_target%/}"
  [[ -f "$oriel_root/Cargo.toml" && -f "$oriel_root/scripts/build-macos.sh" ]] || { printf '%s\n' 'Wybrano nieprawidłowy folder źródeł.' >&2; return 1; }
  [[ ! -e "$oriel_root/.git" && ! -L "$oriel_root/.git" ]] || { printf '%s\n' 'Ten aktualizator obsługuje rozpakowane źródła, a nie repozytorium z .git.' >&2; return 1; }
  [[ "$oriel_target" == *.app && -d "$oriel_target" && ! -L "$oriel_target" ]] || { printf '%s\n' 'Wybrano nieprawidłową aplikację.' >&2; return 1; }
  oriel_target="$("$oriel_python" -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$oriel_target")"
  oriel_parent="${oriel_target%/*}"
  oriel_bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$oriel_target/Contents/Info.plist")"
  [[ "$oriel_bundle_id" == io.oriel.browser.rust ]] || { printf '%s\n' 'To nie jest obsługiwana aplikacja Oriel Browser Rust.' >&2; return 1; }
  oriel_target_identity="$(oriel_identity "$oriel_target")"
  [[ -w "$oriel_parent" ]] || { printf '%s\n' 'Brak prawa zapisu w folderze aplikacji. Zakończono bez jej podmiany.' >&2; return 1; }

  oriel_tmp="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oriel-update.XXXXXX")"
  oriel_stage="$(/usr/bin/mktemp -d "$oriel_parent/.oriel-install.XXXXXX")"
  oriel_backup_dir="$(/usr/bin/mktemp -d "$oriel_parent/.oriel-backup.XXXXXX")"
  oriel_old="$oriel_backup_dir/${oriel_target##*/}"
  /bin/mkdir -p "$HOME/Library/Logs/Oriel Update"
  oriel_log="$(/usr/bin/mktemp "$HOME/Library/Logs/Oriel Update/update.XXXXXX")"
  printf 'Log aktualizacji: %s\n' "$oriel_log"

  /usr/bin/curl --fail --show-error --location --proto '=https' --proto-redir '=https' \
    --connect-timeout 20 --max-time 120 --retry 2 \
    --output "$oriel_tmp/update-source.py" \
    "https://raw.githubusercontent.com/xerbeusz/Oriel/$oriel_commit/scripts/update-source.py"
  printf '%s  %s\n' "$oriel_sha256" "$oriel_tmp/update-source.py" | /usr/bin/shasum -a 256 -c -
  PYTHONUNBUFFERED=1 "$oriel_python" "$oriel_tmp/update-source.py" \
    --root "$oriel_root" --commit "$oriel_commit" --tree "$oriel_tree" --build \
    2>&1 | /usr/bin/tee "$oriel_log"

  oriel_new="$(/usr/bin/sed -n 's/^PASS — standalone candidate: //p' "$oriel_log" | /usr/bin/tail -n 1)"
  [[ -n "$oriel_new" && -d "$oriel_new" && "$oriel_new" != "$oriel_target" ]] || { printf '%s\n' 'Brak potwierdzonej nowej aplikacji; obecna instalacja nie została podmieniona.' >&2; return 1; }
  oriel_new="$("$oriel_python" - "$oriel_new" "$oriel_target" "$HOME/Applications/Oriel Builds" <<'ORIEL_PATHS'
import os, sys
from pathlib import Path
new, old, builds = (Path(p).resolve(strict=True) for p in sys.argv[1:])
if new.name != 'Oriel Browser.app' or new.parent.parent != builds or not new.parent.name.startswith('Oriel-'):
    raise SystemExit('Nieoczekiwana lokalizacja nowej aplikacji; zatrzymano podmianę.')
if os.path.samefile(new, old) or old in new.parents or new in old.parents:
    raise SystemExit('Katalogi obecnej i nowej aplikacji nakładają się; zatrzymano podmianę.')
print(new)
ORIEL_PATHS
  )"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$oriel_new/Contents/Info.plist")" == "$oriel_bundle_id" ]] || { printf '%s\n' 'Nowa aplikacja ma niezgodną tożsamość.' >&2; return 1; }
  /usr/bin/ditto "$oriel_new" "$oriel_stage/ready.app"
  oriel_check_signature "$oriel_stage/ready.app"
  oriel_candidate_identity="$(oriel_identity "$oriel_stage/ready.app")"
  oriel_require_closed
  [[ "$(oriel_identity "$oriel_target")" == "$oriel_target_identity" ]] || { printf '%s\n' 'Obecna aplikacja została w międzyczasie przeniesiona lub zastąpiona. Zatrzymano podmianę.' >&2; return 1; }
  oriel_replace_bundle
  printf '\nZaktualizowano: %s\nKopia poprzedniej aplikacji: %s\n' "$oriel_target" "$oriel_old"
  if /bin/rm -rf -- "$oriel_new"; then
    /bin/rmdir "${oriel_new%/*}" 2>/dev/null || true
  else
    printf 'Pozostała dodatkowa kopia testowa: %s\n' "$oriel_new" >&2
  fi
  printf '%s\n' 'Uruchamiam zaktualizowanego Oriela…'
  /usr/bin/open "$oriel_target"
}

oriel_main "$@"
