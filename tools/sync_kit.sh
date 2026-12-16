#!/bin/sh
# Vendor bookshelf's popup kit into kit/ (bookshelf STYLE.md's controls), or
# check that the vendored copy has not drifted.
#
#   sh tools/sync_kit.sh [--check] [path-to-bookshelf]
#
# Each module is bookshelf's lib/bookshelf_<name>.lua with one mechanical
# change: require("lib/bookshelf_<x>") becomes require("kit/<x>"), plus a
# header line naming its source. Nothing else is edited by hand, so the
# check is exact. Modules bookends does not want whole (the shelf's fonts
# setting, chip bar, widget, cover progress, gesture zones, anti-ghosting,
# night mode repair) are small
# bookends-authored shims in kit/ under the same names, NOT synced: see the
# SHIMS list, and each shim's header.
#
# A missing bookshelf checkout is a SKIP, not a failure (contributors clone
# one repo), like check_token_parity.sh.

MODULES="popup_kit color colour_text colour_runs space text_segments chip_button cap_centre text_fit slider editor_page page_dialog color_palette"
SHIMS="fonts i18n chip_bar widget cover_progress gesture_zones anti_ghost night_mode_sync"

check=0
if [ "$1" = "--check" ]; then check=1; shift; fi
here=$(cd "$(dirname "$0")/.." && pwd)
src=${1:-$here/../bookshelf.koplugin}/lib

if [ ! -d "$src" ]; then
    echo "SKIP  kit sync: no bookshelf checkout at $src"
    exit 0
fi

gen() {
    printf -- '-- kit/%s.lua: generated from bookshelf.koplugin lib/bookshelf_%s.lua by tools/sync_kit.sh. Do not edit; change it in bookshelf and re-sync.\n' "$1" "$1"
    sed 's#require("lib/bookshelf_\([a-z0-9_]*\)")#require("kit/\1")#g' "$src/bookshelf_$1.lua"
}

status=0
for m in $MODULES; do
    if [ ! -f "$src/bookshelf_$m.lua" ]; then
        echo "FAIL  bookshelf has no lib/bookshelf_$m.lua"; status=1; continue
    fi
    if [ $check -eq 1 ]; then
        if gen "$m" | diff -q - "$here/kit/$m.lua" >/dev/null 2>&1; then
            echo "ok    kit/$m.lua matches bookshelf"
        else
            echo "FAIL  kit/$m.lua has DRIFTED from bookshelf (run tools/sync_kit.sh)"; status=1
        fi
    else
        gen "$m" > "$here/kit/$m.lua"
        echo "sync  kit/$m.lua"
    fi
done
for s in $SHIMS; do
    [ -f "$here/kit/$s.lua" ] || { echo "FAIL  shim kit/$s.lua is missing"; status=1; }
done
exit $status
