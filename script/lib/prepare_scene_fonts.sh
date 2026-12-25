#!/bin/bash
# SPDX-License-Identifier: MIT
# Build the small, static subset of FreeType used by the scene providers.
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/prepare_scene_fonts.sh"
cd "$(dirname "$script")/../.."
version=2.15.0
sha=93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5
cache="$PWD/.build/scene-fonts"
arch="$(uname -m)"
key="$(shasum -a 256 "$script" | cut -c1-12)"
out="$cache/$version-$arch-$key"
if [[ -f "$out/libfreetype.a" && -f "$out/FreeType-LICENSE.txt" ]]; then
  echo "$out"
  exit 0
fi
mkdir -p "$cache"
work="$(mktemp -d "$cache/.build.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
file="freetype-$version.tar.xz"
if [[ ! -f "$cache/$file" ]]; then
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 --max-time 90 \
    "https://download.savannah.gnu.org/releases/freetype/$file" -o "$work/$file"
else
  cp "$cache/$file" "$work/$file"
fi
cd "$work"
echo "$sha  $file" | shasum -a 256 --check --status || { echo "Invalid FreeType archive" >&2; exit 1; }
tar -xf "$file"
mv "$file" "$cache/$file"
cd "freetype-$version"
# Only SFNT TrueType and OpenType outlines. Omit optional image decoders,
# embedded SVG, compressed font formats and operating-system font discovery.
grep -E 'autofit_module|tt_driver|cff_driver|psaux_module|psnames_module|pshinter_module|sfnt_module|ft_smooth_renderer' \
  include/freetype/config/ftmodule.h > modules.h
sed '/^#define FT_CONFIG_OPTION_USE_ZLIB/d' include/freetype/config/ftoption.h > options.h
xcrun clang -c -O2 -arch "$arch" -mmacosx-version-min=14.0 -fvisibility=hidden \
  -DFT2_BUILD_LIBRARY '-DFT_CONFIG_MODULES_H="modules.h"' '-DFT_CONFIG_OPTIONS_H="options.h"' \
  -I. -Iinclude src/base/{ftbase,ftinit,ftsystem,ftdebug,ftbitmap,ftglyph,ftmm,ftgasp}.c \
  src/{autofit/autofit,truetype/truetype,cff/cff,sfnt/sfnt,psaux/psaux,psnames/psnames,pshinter/pshinter,smooth/smooth}.c
mkdir "$work/result"
xcrun libtool -static -o "$work/result/libfreetype.a" ./*.o
cp -R include "$work/result/"
cp docs/FTL.TXT "$work/result/FreeType-LICENSE.txt"
# An independent renderer build can finish while this one is compiling.
if [[ ! -d "$out" ]]; then mv "$work/result" "$out"; fi
echo "$out"
