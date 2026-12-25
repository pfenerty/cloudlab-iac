#!/usr/bin/env bash
# Render every diagram in src/ to out/<name>.svg and out/<name>.png, with the
# theme's fonts. Uses d2 from PATH, or nixpkgs' d2 through nix if it isn't one.
#
#   docs/diagrams/render.sh            # all diagrams
#   docs/diagrams/render.sh 01-overview # one, by name (no extension)
#   WATCH=1 docs/diagrams/render.sh 01-overview   # live preview in a browser
set -euo pipefail
cd "$(dirname "$0")"

if command -v d2 >/dev/null; then
  d2=(d2)
else
  d2=(nix --extra-experimental-features "nix-command flakes" run nixpkgs#d2 --)
fi

fonts=(
  --font-regular fonts/CommitMono-400-Regular.ttf
  --font-bold fonts/CommitMono-700-Regular.ttf
  --font-italic fonts/CommitMono-400-Italic.ttf
)

names=("$@")
if [ ${#names[@]} -eq 0 ]; then
  for f in src/*.d2; do names+=("$(basename "$f" .d2)"); done
fi

for n in "${names[@]}"; do
  if [ -n "${WATCH:-}" ]; then
    exec "${d2[@]}" "${fonts[@]}" --watch "src/$n.d2" "out/$n.svg"
  fi
  "${d2[@]}" "${fonts[@]}" "src/$n.d2" "out/$n.svg"
  "${d2[@]}" "${fonts[@]}" --scale 2 "src/$n.d2" "out/$n.png"
done
