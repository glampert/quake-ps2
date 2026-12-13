#!/usr/bin/env bash
#
# Builds the GitHub release packages from clean trees: the debug, release_lto,
# iso_debug and iso_release_lto CMake presets, each from an empty build/<preset>/
# (the disc builds' ELFs alone, not their images), then github_rel_<version>/
# at the repo root with one folder and one zip per config (debug, and release,
# which ships the LTO builds):
#
#   q1ps2_<config>_<version>/
#     quake.elf
#     quake_unstripped.elf  only with -u
#     quake_disc.elf        the config's disc build (build/iso_debug/ or
#                           build/iso_release_lto/)
#     quake_disc_unstripped.elf  only with -u
#     make_iso.py           makes a disc image from quake_disc.elf and the
#                           player's id1/
#     LICENSE               the GPL, which the binaries must ship with
#     RELEASE_NOTES.txt     misc/RELEASE_NOTES.txt, @VERSION@ and @COMMIT@ filled in
#     id1/
#       config.cfg      the committed default (HEAD), not the working copy
#       music/          empty, for the player's trackNN.adp files
#
# The player adds the paks (id1/pak0.pak, and pak1.pak for the registered
# game), and for a disc image runs
# `python3 make_iso.py --elf quake_disc.elf --data id1 -o quake.iso` in the
# release folder. The zips are what gets attached to the GitHub release.

set -euo pipefail

usage() {
    cat <<EOF
Usage: $(basename "$0") [-f] [-u] [version]

  version   Release version. Defaults to the one the game reports, QuakeSpasm's
            (QUAKESPASM_VERSION, _VER_PATCH and _VER_SUFFIX in src/quake/quakedef.h).
  -f        Replace an existing github_rel_<version>/ folder.
  -u        Also package quake_unstripped.elf (the symbols, for addr2line).
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$repo_root"

force=0
unstripped=0
version=""
for arg in "$@"; do
    case "$arg" in
        -f|--force) force=1 ;;
        -u|--unstripped) unstripped=1 ;;
        -h|--help)  usage; exit 0 ;;
        -*)         usage >&2; die "unknown option '$arg'" ;;
        *)
            [ -z "$version" ] || die "more than one version given"
            version="$arg"
            ;;
    esac
done

# QUAKESPASM_VER_STRING, as the console prints it: "0.97.0", plus the suffix
# when it is defined as a string literal ("-beta1"), not left empty.
if [ -z "$version" ]; then
    version="$(awk '
        $1 == "#define" && $2 == "QUAKESPASM_VERSION"    { major = $3 }
        $1 == "#define" && $2 == "QUAKESPASM_VER_PATCH"  { patch = $3 }
        $1 == "#define" && $2 == "QUAKESPASM_VER_SUFFIX" && $3 ~ /^"/ { suffix = $3; gsub(/"/, "", suffix) }
        END { if (major != "" && patch != "") print major "." patch suffix }
    ' src/quake/quakedef.h)"
    [ -n "$version" ] || die "no QUAKESPASM_VERSION in src/quake/quakedef.h; pass the version explicitly"
fi
[[ "$version" =~ ^[A-Za-z0-9._-]+$ ]] || die "version '$version' has characters unfit for a file name"

out_dir="github_rel_$version"
if [ -e "$out_dir" ] && [ "$force" -eq 0 ]; then
    die "$out_dir already exists; remove it or pass -f to replace it"
fi

release_notes="misc/RELEASE_NOTES.txt"
make_iso="src/tools/scripts/make_iso.py"
for file in LICENSE "$release_notes" "$make_iso"; do
    [ -f "$file" ] || die "$file is missing"
done

commit="$(git rev-parse HEAD)"

# Not fatal: a release cut from uncommitted changes is sometimes intended.
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    echo "warning: uncommitted changes in tracked files; the ELFs are built from the working tree," \
         "not from commit $commit that the release notes point to." >&2
fi
if ! git diff --quiet HEAD -- id1/config.cfg; then
    echo "warning: id1/config.cfg differs from HEAD; the packages ship the committed one." >&2
fi

# The packages and the presets they ship: "<package config>:<preset>:<disc preset>". The release
# package is the link-time optimized build since 2026-12-13 (the user's call, after quake2-ps2's
# console captures showed LTO cutting the demos' CPU work there; its cost here is 67 KB more
# code, .claude/rules/memory-budget.md).
packages=(debug:debug:iso_debug release:release_lto:iso_release_lto)
presets=()
for entry in "${packages[@]}"; do
    IFS=: read -r _ preset disc_preset <<< "$entry"
    presets+=("$preset" "$disc_preset")
done

# Each preset from an empty tree. The disc builds' plain presets make the ELF alone: their
# -image presets would also make an image from the repo's id1/.
for preset in "${presets[@]}"; do
    echo "==> cmake --workflow --preset $preset"
    rm -rf "build/$preset"
    cmake --workflow --preset "$preset" || die "the $preset build failed"
done

elfs=(quake.elf)
[ "$unstripped" -eq 0 ] || elfs+=(quake_unstripped.elf)

for preset in "${presets[@]}"; do
    for elf in "${elfs[@]}"; do
        [ -f "build/$preset/$elf" ] || die "build/$preset/$elf is missing after the build"
    done
done

# Only now that every build succeeded, so a failed run leaves the old packages alone.
rm -rf "$out_dir"
mkdir -p "$out_dir"

for entry in "${packages[@]}"; do
    IFS=: read -r config preset disc_preset <<< "$entry"
    name="q1ps2_${config}_${version}"
    pkg="$out_dir/$name"

    echo "==> packaging $name"
    mkdir -p "$pkg/id1/music"
    for elf in "${elfs[@]}"; do
        cp "build/$preset/$elf" "$pkg/"
        cp "build/$disc_preset/$elf" "$pkg/${elf/quake/quake_disc}"
    done
    cp "$make_iso" "$pkg/"
    cp LICENSE "$pkg/"
    sed -e "s/@VERSION@/$version/g" -e "s/@COMMIT@/$commit/g" "$release_notes" > "$pkg/RELEASE_NOTES.txt"
    git show HEAD:id1/config.cfg > "$pkg/id1/config.cfg"

    (cd "$out_dir" && zip -r -9 -q "$name.zip" "$name" -x "*.DS_Store" -x "__MACOSX/*")
done

echo
echo "Release $version packaged in $out_dir/:"
ls -l "$out_dir"/*.zip
