#!/bin/bash
# LiveTake ECS · monta o LiveTake.app e o LiveTake.dmg neste Mac (duplo clique no Finder).
#
# Precisa só das Command Line Tools da Apple (grátis). Se faltarem, o Mac abre a instalação:
# instale e rode este arquivo de novo. Nada é pago e nada é baixado da internet além disso.
#
#   Saída: ~/Desktop/LiveTake.dmg   (LIVETAKE_DMG_OUT=/outra/pasta para mudar)
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${LIVETAKE_DMG_OUT:-$HOME/Desktop}"
LOG="$HOME/Library/Caches/LiveTake-build.log"
mkdir -p "$(dirname "$LOG")"

say()  { printf '\n\033[1;33m▸ %s\033[0m\n' "$*"; }
fail() { printf '\n\033[1;31m✗ %s\033[0m\nRegistro completo: %s\nPode fechar esta janela.\n' "$*" "$LOG"; exit 1; }
trap 'fail "Parou no passo acima."' ERR

[[ "$(uname -s)" == Darwin ]] || fail "Este script roda só no Mac."
if ! xcrun --find swift >/dev/null 2>&1; then
  xcode-select --install >/dev/null 2>&1 || true
  fail "Faltam as Command Line Tools da Apple. Instale pela janela que abriu e rode de novo."
fi

say "1/2 · Compilando o LiveTake (1–3 min na primeira vez)"
"$REPO/Packaging/build_app.sh" "$OUT" >"$LOG" 2>&1 || fail "A compilação falhou."
tail -1 "$LOG"

say "2/2 · Pronto"
echo "LiveTake.dmg está em $OUT. Abrindo…"
open "$OUT/LiveTake.dmg"
