#!/usr/bin/env bash
# Authentication regressions are mandatory before publishing a local app ZIP.
set -euo pipefail
if ! command -v node >/dev/null 2>&1 ||
    ! node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 18 ? 0 : 1)' >/dev/null 2>&1; then
    echo "Testy uwierzytelniania wymagają Node.js 18 lub nowszego w PATH." >&2
    echo "Zainstaluj aktualne wydanie LTS z https://nodejs.org/ i uruchom budowanie ponownie." >&2
    exit 2
fi
