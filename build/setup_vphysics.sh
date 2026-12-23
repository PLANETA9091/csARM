#!/bin/bash
# csARM — fetch the IVP/Havok physics source and compile it for Android
#   usage: NDKROOT=/path/to/ndk build/setup_vphysics.sh [workspace_root]
#   env:   CC, OPT, JOBS (as in build/trybuild.sh)
#   out:   obj/vphysics/*.o, linked into libvphysics.so by build/link.sh
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
R="$(cd "${1:-$SCRIPT_DIR/..}" && pwd)"
MIRROR=${VPHYSICS_MIRROR:-https://github.com/fortemoh/CounterStrike_AA.git}
PINNED_SHA=120d0b245e4a85ba7955feb575861252407b224d
PATCH="$SCRIPT_DIR/../patches/vphysics/csgo2019_interfaces.patch"
SRC="$R/.cache/vphysics"
ENGINE="$R/c15"
OUT="$R/obj/vphysics"
ERR="$R/err/vphysics"
CC=${CC:-aarch64-linux-android27-clang}
OPT=${OPT:--O2}
JOBS=${JOBS:-4}
export PATH="${NDKROOT%/}/toolchains/llvm/prebuilt/linux-x86_64/bin:$PATH"

if [ ! -d "$SRC/.git" ]; then
  rm -rf "$SRC"
  mkdir -p "$R/.cache"
  git clone -q --filter=blob:none --no-checkout "$MIRROR" "$SRC"
  git -C "$SRC" sparse-checkout set --no-cone /vphysics/ /ivp/
fi
if [ "$(git -C "$SRC" rev-parse HEAD)" = "$PINNED_SHA" ] && git -C "$SRC" apply --reverse --check "$PATCH" 2>/dev/null; then
  echo "physics source already patched"
else
  git -C "$SRC" checkout -q -f --detach "$PINNED_SHA"
  git -C "$SRC" apply --whitespace=nowarn "$PATCH"
fi
echo "physics source commit: $(git -C "$SRC" rev-parse HEAD)"

mkdir -p "$OUT" "$ERR"
DEF="-std=gnu++17 -include $SCRIPT_DIR/protocompat.h -include $ENGINE/thirdparty/sse2neon/sse_shim.h -Wno-narrowing -Wno-register -DNDEBUG -DX64BITS -DPOSIX=1 -D_POSIX=1 -DLINUX=1 -D_LINUX=1 -DGNUC=1 -DPLATFORM_64BITS=1 -DCOMPILER_GCC=1 -DANDROID=1 -DCSARM_PORT=1 -DCSTRIKE15 -Dstricmp=strcasecmp -D_stricmp=strcasecmp -Dstrnicmp=strncasecmp -D_strnicmp=strncasecmp -D_DLL_EXT=.so"
ENGINE_INC="-I $ENGINE/common -I $ENGINE/public -I $ENGINE/public/tier0 -I $ENGINE/public/tier1 -I $ENGINE/public/mathlib -I $ENGINE/thirdparty -I $ENGINE/thirdparty/sse2neon"
IVP="$SRC/ivp"
HAVOK="$IVP/havana/havok"
IVP_INC="-I $IVP/ivp_physics -I $IVP/ivp_utility -I $IVP/ivp_compact_builder -I $IVP/ivp_collision -I $IVP/ivp_controller -I $IVP/ivp_surface_manager -I $IVP/ivp_intern"

build_one() {
  local src="$1" opt="$2" flags="$3"
  local name="${src#"$SRC"/}"
  name="$(echo "${name#"$ENGINE"/}" | tr '/' '_')"
  local obj="$OUT/$name.o"
  if [ -s "$obj" ] && [ "$obj" -nt "$src" ] && [ "$obj" -nt "$SCRIPT_DIR/setup_vphysics.sh" ]; then
    return 0
  fi
  if ! $CC -c -fPIC $OPT $opt -ffunction-sections -fdata-sections -w $DEF $flags "$src" -o "$obj" > "$ERR/$name.log" 2>&1; then
    rm -f "$obj"
    echo "::error::$name failed to compile"
    grep -a "error:" "$ERR/$name.log" | head -5
    return 1
  fi
}
export -f build_one
export SRC ENGINE OUT ERR CC OPT DEF SCRIPT_DIR

list_component() {
  local dir="$SRC/$1" flags="$2"
  local file opt
  sed -nE 's/^target_sources\([^ ]+ PRIVATE "?([^" )]+)"?\).*/\1/p' "$dir/CMakeLists.txt" | while read -r file; do
    opt="$({ grep -F "set_source_files_properties($file PROPERTIES COMPILE_FLAGS " "$dir/CMakeLists.txt" || true; } | grep -oE '[-]O[0-9]' || true)"
    case "$file" in
      '${SRCDIR}/'*) file="$ENGINE/${file#'${SRCDIR}/'}" ;;
      *) file="$(realpath -s "$dir/$file")" ;;
    esac
    printf '%s\0%s\0%s\0' "$file" "$opt" "$flags"
  done
}

{
  list_component ivp/havana/havok/hk_base "-I $HAVOK $ENGINE_INC"
  list_component ivp/havana/havok/hk_math "-I $HAVOK $ENGINE_INC"
  list_component ivp/havana/havok/hk_physics/constraint "-DHAVANA_CONSTRAINTS -DIVP_VERSION_SDK -I $IVP/ivp_physics -I $HAVOK -I $IVP -I $IVP/ivp_utility -I $IVP/ivp_controller $ENGINE_INC"
  list_component ivp/ivp_compact_builder "-DIVP_VERSION_SDK $IVP_INC $ENGINE_INC"
  list_component ivp/ivp_physics "-DHAVANA_CONSTRAINTS -DIVP_VERSION_SDK $IVP_INC $ENGINE_INC"
  list_component vphysics "-DHAVANA_CONSTRAINTS -DHAVOK_MOPP -I $SRC/vphysics $IVP_INC -I $HAVOK -I $IVP/havana $ENGINE_INC"
} | xargs -0 -n3 -P "$JOBS" bash -c 'build_one "$@"' _

echo "physics objects: $(find "$OUT" -name '*.o' | wc -l)"
