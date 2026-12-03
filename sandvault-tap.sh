#!/usr/bin/env bash
# Build, test, and audit the local sandvault formula change.
# Symlinks this repo as the homebrew/core tap, runs verification,
# and cleans up the symlink (plus any install) on exit.

set -Eeuo pipefail

KEEP=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --keep) KEEP=1 ;;
    -h|--help)
      sed -n '2,8p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "ERROR: unknown option '$1'" >&2
      echo "Usage: $(basename "$0") [--keep]" >&2
      exit 2
      ;;
  esac
  shift
done
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAP_PARENT="/opt/homebrew/Library/Taps/homebrew"
TAP_LINK="${TAP_PARENT}/homebrew-core"
FORMULA="sandvault"
FORMULA_FILE="${REPO}/Formula/s/sandvault.rb"

# Settings for every brew command here, cleanup included:
# - no auto-update, and load formulae from the linked tap rather than the API
# - developer mode, since building from source is what this script is for;
#   without it brew warns "building from source is not supported"
# - no autoremove: uninstalling sandvault would otherwise also uninstall its
#   build dependencies (rust, llvm, z3: over 2GB), to be installed again by
#   the next run
# - no periodic `brew cleanup` after install, which is slow and unrelated
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_FROM_API=1
export HOMEBREW_DEVELOPER=1
export HOMEBREW_NO_AUTOREMOVE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1

BREW_PREFIX="$(brew --prefix)"
CELLAR_DIR="${BREW_PREFIX}/Cellar/${FORMULA}"

CREATED_LINK=0
CREATED_PARENT=0
TRUSTED_TAP=0
TARBALL_DIR=""
FORMULA_BACKUP=""

cleanup() {
  set +e
  if [[ "${KEEP}" -eq 1 && -d "${CELLAR_DIR}" ]]; then
    echo ">>> Keeping ${FORMULA} installed (--keep). When done, remove it with:"
    echo "      brew uninstall ${FORMULA}"
    echo "    after 'sv2 uninstall' if you ran 'sv2 install' only for this test"
  elif [[ -d "${CELLAR_DIR}" ]]; then
    echo ">>> Uninstalling ${FORMULA}"
    brew uninstall "${FORMULA}"
  fi
  # Untrust the tap if this script trusted it. This needs the tap link, which
  # is how brew resolves the tap name, so it comes before the link is removed.
  if [[ "${TRUSTED_TAP}" -eq 1 ]]; then
    brew untrust --tap homebrew/core
  fi
  # Restore the formula as it was before this script patched it, uncommitted
  # edits included, and remove the tarball
  if [[ -n "${FORMULA_BACKUP}" && -f "${FORMULA_BACKUP}" ]]; then
    cp "${FORMULA_BACKUP}" "${FORMULA_FILE}"
  fi
  rm -rf "${TARBALL_DIR:-}"
  if [[ "${CREATED_LINK}" -eq 1 && -L "${TAP_LINK}" ]]; then
    if [[ "$(readlink "${TAP_LINK}")" == "${REPO}" ]]; then
      rm "${TAP_LINK}"
      echo ">>> Removed symlink ${TAP_LINK}"
    fi
  fi
  if [[ "${CREATED_PARENT}" -eq 1 && -d "${TAP_PARENT}" ]] && [[ -z "$(ls -A "${TAP_PARENT}")" ]]; then
    rmdir "${TAP_PARENT}"
    echo ">>> Removed empty ${TAP_PARENT}"
  fi
}
trap cleanup EXIT

if [[ -d "${CELLAR_DIR}" ]]; then
  echo "ERROR: ${FORMULA} is already installed." >&2
  echo "Run 'brew uninstall ${FORMULA}' first so this script tests a fresh build." >&2
  exit 1
fi

if [[ -e "${TAP_LINK}" && ! -L "${TAP_LINK}" ]]; then
  echo "ERROR: ${TAP_LINK} exists and is a real directory, not a symlink." >&2
  echo "Refusing to overwrite. Move or remove it manually first." >&2
  exit 1
fi

if [[ -L "${TAP_LINK}" ]]; then
  current="$(readlink "${TAP_LINK}")"
  if [[ "${current}" != "${REPO}" ]]; then
    echo "ERROR: ${TAP_LINK} already symlinks to ${current}" >&2
    echo "Remove it manually before running this script." >&2
    exit 1
  fi
  echo ">>> Tap link already points to ${REPO}"
else
  if [[ ! -d "${TAP_PARENT}" ]]; then
    mkdir -p "${TAP_PARENT}"
    CREATED_PARENT=1
  fi
  ln -s "${REPO}" "${TAP_LINK}"
  CREATED_LINK=1
  echo ">>> Linked ${TAP_LINK} -> ${REPO}"
fi

# This checkout's origin is a fork, so brew does not trust it as homebrew/core.
# Trust the tap for the length of this run, unless it is trusted already, in
# which case it is left alone here and in cleanup.
TRUST_BEFORE="$(brew trust --json v1)"
brew trust --tap homebrew/core
if [[ "$(brew trust --json v1)" != "${TRUST_BEFORE}" ]]; then
  TRUSTED_TAP=1
fi

SANDVAULT_SRC="$(cd "${REPO}/../sandbox/sandvault" && pwd)"

# Detect version from the local source
SV_VERSION="$("${SANDVAULT_SRC}/sv" --version | awk '{print $3}')"
echo ">>> Detected version: ${SV_VERSION}"

# Create the tarball the way GitHub makes a release tarball: git archive, so
# it holds tracked files only (no sv2/target, logs or node_modules) under a
# version-tagged directory name, which is how brew detects the version.
# Uncommitted changes to tracked files are included; untracked files are not.
TARBALL_DIR="$(mktemp -d -t sandvault.XXXXXX)"
TARBALL="${TARBALL_DIR}/sandvault-${SV_VERSION}.tar.gz"
SRC_REF="$(git -C "${SANDVAULT_SRC}" stash create)"
SRC_REF="${SRC_REF:-HEAD}"
git -C "${SANDVAULT_SRC}" archive --format=tar.gz --prefix="sandvault-${SV_VERSION}/" \
  -o "${TARBALL}" "${SRC_REF}"
TARBALL_SHA="$(shasum -a 256 "${TARBALL}" | awk '{print $1}')"
echo ">>> Created tarball from ${SANDVAULT_SRC} at $(git -C "${SANDVAULT_SRC}" rev-parse --short "${SRC_REF}")"
if [[ -n "$(git -C "${SANDVAULT_SRC}" ls-files --others --exclude-standard)" ]]; then
  echo ">>> Note: untracked files in ${SANDVAULT_SRC} are not in the tarball"
fi

# Temporarily patch the formula to use the local tarball
FORMULA_BACKUP="${TARBALL_DIR}/sandvault.rb.orig"
cp "${FORMULA_FILE}" "${FORMULA_BACKUP}"
sed -i '' "s|url \"https://.*\"|url \"file://${TARBALL}\"|" "${FORMULA_FILE}"
sed -i '' "/^  url/,/^  sha256/{s|sha256 \"[a-f0-9]*\"|sha256 \"${TARBALL_SHA}\"|;}" "${FORMULA_FILE}"
# Remove the bottle block so brew doesn't try to use a cached bottle
sed -i '' '/^  bottle do$/,/^  end$/d' "${FORMULA_FILE}"
# and squeeze the blank lines it leaves, or brew style reports Layout/EmptyLines
cat -s "${FORMULA_FILE}" >"${TARBALL_DIR}/sandvault.rb.squeezed"
mv "${TARBALL_DIR}/sandvault.rb.squeezed" "${FORMULA_FILE}"

echo ">>> brew install --build-from-source ${FORMULA}"
brew install --build-from-source "${FORMULA}"

echo ">>> brew test ${FORMULA}"
brew test "${FORMULA}"

# brew audit also runs the brew style checks on the formula
echo ">>> brew audit --strict ${FORMULA}"
brew audit --strict "${FORMULA}"

echo ">>> All checks passed"
