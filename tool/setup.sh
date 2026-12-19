#!/usr/bin/env bash
# Installs or updates the project's toolchain (Ubuntu/Debian); safe to rerun,
# e.g. after a version bump. The versions are the ones CI uses, read from
# .github/, so they are pinned in one place.
#
#   tool/setup.sh
#
# - system packages: only the missing ones, with sudo
# - Flutter: the SDK on the PATH is switched to the pinned version; without
#   one it is cloned to $FLUTTER_DIR (default ~/flutter)
# - uv in ~/.local/bin, and the Python environment rl/.venv with the linters
# - the Dart packages of pubspec.lock
set -euo pipefail
cd "$(dirname "$0")/.."

step() { printf '\n== %s\n' "$*"; }
die() { echo "error: $*" >&2; exit 1; }

flutter_version=$(sed -nE 's/^ *flutter-version: *([0-9.]+) *$/\1/p' \
  .github/actions/setup-flutter/action.yml)
uv_version=$(sed -nE 's/.*uv==([0-9.]+).*/\1/p' .github/workflows/main.yml)
[[ -n "$flutter_version" ]] || die "no flutter-version in setup-flutter/action.yml"
[[ -n "$uv_version" ]] || die "no uv==<version> in workflows/main.yml"

step "System packages"
# clang and lld build the web's wasm kernels (kernels/build_web.sh).
packages=(
  git curl unzip xz-utils cmake pkg-config clang lld ninja-build libgtk-3-dev
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
)
missing=()
for package in "${packages[@]}"; do
  status=$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null || true)
  [[ "$status" == "install ok installed" ]] || missing+=("$package")
done
if ((${#missing[@]})); then
  echo "installing: ${missing[*]}"
  sudo apt-get update -y
  sudo apt-get install -y --no-install-recommends "${missing[@]}"
else
  echo "all installed"
fi

step "Flutter $flutter_version"
if flutter_bin=$(command -v flutter); then
  sdk=$(dirname "$(dirname "$(readlink -f "$flutter_bin")")")
  [[ -e "$sdk/.git" ]] || die "$sdk is not a git checkout (snap?): remove it and rerun"
else
  sdk=${FLUTTER_DIR:-$HOME/flutter}
  [[ -e "$sdk/.git" ]] || git clone --depth 1 --branch "$flutter_version" \
    https://github.com/flutter/flutter.git "$sdk"
fi
tag="refs/tags/$flutter_version"
git -C "$sdk" rev-parse --quiet --verify "$tag^{commit}" >/dev/null ||
  git -C "$sdk" fetch --quiet origin "$tag:$tag"
if [[ $(git -C "$sdk" rev-parse HEAD) != $(git -C "$sdk" rev-parse "$tag^{commit}") ]]; then
  # Kept in the SDK's stash, not thrown away.
  if [[ -n $(git -C "$sdk" status --porcelain --untracked-files=no) ]]; then
    echo "stashing local changes in $sdk"
    git -C "$sdk" stash push --quiet -m "before Flutter $flutter_version"
  fi
  git -C "$sdk" -c advice.detachedHead=false checkout --quiet "$flutter_version"
fi
export PATH="$sdk/bin:$HOME/.local/bin:$PATH"
flutter config --enable-linux-desktop --enable-web >/dev/null
flutter --version

step "uv $uv_version"
if [[ $(uv --version 2>/dev/null || true) != "uv $uv_version "* ]]; then
  curl -LsSf "https://astral.sh/uv/$uv_version/install.sh" |
    env UV_INSTALL_DIR="$HOME/.local/bin" UV_NO_MODIFY_PATH=1 sh
  hash -r
fi
uv --version

step "Python environment (rl/.venv)"
uv sync --project rl --group lint --locked

step "Dart packages"
flutter pub get --enforce-lockfile

step "Done"
echo "If a new shell does not find flutter or uv, add to ~/.bashrc:"
echo "  export PATH=\"$sdk/bin:\$HOME/.local/bin:\$PATH\""
echo "Restart the editor's Dart analysis server after a Flutter update."
