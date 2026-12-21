#!/bin/sh
# Copies the C core into src/core/ so that this folder is a complete Arduino library.
#
#   ./sync.sh          copy
#   ./sync.sh --check  change nothing, fail if the copy is out of date
#
# Why a copy: the Arduino builder compiles only what is inside the library's own src/ folder. It cannot be told about
# files elsewhere, and it offers a library no way to pass compiler options. Never edit src/core/ by hand: change core/
# and run this again.
#
# Two files get a small addition, because a library cannot pass options:
#   btm.h  includes btm_board.h, which sets the table sizes for the board
#   btm.c  ends with the node itself, so that the memory report after compiling includes it and no heap is needed
set -eu
here=$(cd "$(dirname "$0")" && pwd)
core=$here/../core
out=$here/src/core

content() { # what the copy of file $1 should contain
    case $1 in
    include/btm.h)
        awk '{ print } /^#define BTM_H$/ { print "#include \"../../btm_board.h\" /* added by arduino/sync.sh */"; n++ }
             END { exit n != 1 }' "$core/$1" ;;
    src/btm.c)
        cat "$core/$1"
        printf '\n/* Added by arduino/sync.sh */\nstatic btm_node the_node;\n'
        printf 'btm_node *btm_the_node(void) { return &the_node; }\n' ;;
    *) cat "$core/$1" ;;
    esac
}

case ${1:-} in
''|--check) ;;
*) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac
if [ "${1:-}" != --check ]; then mkdir -p "$out/include" "$out/src/monocypher"; fi
for path in "$core"/include/btm.h "$core"/src/btm*.[ch] \
            "$core"/src/monocypher/*.[ch] "$core"/src/monocypher/LICENCE.md; do
    file=${path#"$core/"}
    if [ "${1:-}" = --check ]; then
        content "$file" | cmp -s - "$out/$file" || { echo "src/core/$file is out of date: run ./sync.sh"; exit 1; }
    else
        content "$file" > "$out/$file"
    fi
done
echo "src/core is up to date"
