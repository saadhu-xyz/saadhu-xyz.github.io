#!/bin/bash
# Anton — Linux CLI installer.
#
#   curl -fsSL https://saadhu-xyz.github.io/install-linux.sh | bash
#
# Two of its own flags pick whether the desktop window comes too — Anton in a
# window of its own, with an app-menu entry, a separate download from the server:
#
#   --desktop    the server and the window
#   --headless   the server only
#
# With neither, the window comes when this runs in a graphical session
# ($WAYLAND_DISPLAY or $DISPLAY), or is already installed and so is upgraded;
# over SSH to a headless box it does not.
#
# Two more install something other than the newest prod release
# (plan/FEATURE-release-channels.md in the anton repo):
#
#   --dev              the newest build of either channel, dev or prod — what an
#                      install that takes dev builds is offered
#   --version <tag>    exactly that build, e.g. v1.8.7-dev.3 or v1.8.5
#
# Both read the build list, which needs jq or python3. Installing a dev build
# (or passing --dev) also sets the install's channel to dev, so
# `anton --update` keeps offering dev builds. The window, when it comes, is the
# one that build's release carries.
#
# Every other flag is passed straight through to the server's installer inside
# the tarball:
#
#   curl -fsSL https://saadhu-xyz.github.io/install-linux.sh | bash -s -- --headless --no-startup
#
# Among them --worker-only, for only a worker on another machine (a Raspberry
# Pi, say) working for the Anton on a home box. It never brings the window:
#
#   curl -fsSL https://saadhu-xyz.github.io/install-linux.sh | bash -s -- --worker-only --ticketing <home box>
#
# It takes the tarball for this machine's CPU: x86-64 or 64-bit ARM.
#
# ---------------------------------------------------------------------------
# What it does NOT do
#
# It does not install anything itself. It reads the published manifest, fetches
# the tarball for this machine, checks it against the SHA256 the manifest
# names, unpacks it, and runs the `install-anton.sh` that ships inside — and
# the same for the desktop window's tarball and its `install-anton-desktop.sh`.
#
# That delegation is the whole design, and it is the same one the macOS
# installer uses. The install steps — laying down the binaries, the Claude Code
# plugin, the systemd user units, enabling lingering, starting the services,
# printing the pairing QR — live in exactly one place, inside the release,
# versioned with the build they install. A copy here would be a second place to
# fix every time they change, and would install a v2 tarball the way v1 used to
# want.
#
# Unlike macOS there is no Gatekeeper story here: nothing is signed, quarantined
# or blocked on Linux. This exists for the ordinary reason — one line is easier
# than "download, verify, untar, read the README, run the installer".
#
# Env overrides (for testing against a staging manifest):
#   ANTON_MANIFEST_URL   default https://saadhu-xyz.github.io/releases.json
#   ANTON_BUILD_LIST_URL default the builds.json asset of anton-releases
# ---------------------------------------------------------------------------

# Everything lives in functions and nothing runs until the final line, so a
# connection that drops mid-pipe leaves a partial script that defines a few
# functions and exits — rather than one that half-installs.

set -euo pipefail

MANIFEST_URL="${ANTON_MANIFEST_URL:-https://saadhu-xyz.github.io/releases.json}"
BUILD_LIST_URL="${ANTON_BUILD_LIST_URL:-https://github.com/saadhu-xyz/anton-releases/releases/download/builds/builds.json}"

WORK=""

die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
info() { printf '\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '\033[2m    %s\033[0m\n' "$*"; }

cleanup() {
  [[ -n "$WORK" && -d "$WORK" ]] && rm -rf "$WORK" 2>/dev/null || true
}

require_linux() {
  [[ "$(uname -s)" == "Linux" ]] ||
    die "this installer is Linux-only. On a Mac, run:
    curl -fsSL ${MANIFEST_URL%/*}/install.sh | bash"

  # Root would create ~/.anton and ~/.claude owned by root, and the services
  # run as a normal user. Catching it here means the message arrives before
  # anything has been downloaded.
  [[ "${EUID:-$(id -u)}" -ne 0 ]] ||
    die "do not run this as root — Anton installs into your own \$HOME."

  local machine; machine="$(uname -m)"
  case "$machine" in
    x86_64|aarch64) ;;
    armv7l|armv6l) die "this is a 32-bit ARM system ($machine); Anton is published for 64-bit ARM.
    On a Raspberry Pi 4 or 5, install the 64-bit Raspberry Pi OS." ;;
    *) die "unsupported architecture: $machine (x86-64 and 64-bit ARM are published)" ;;
  esac

  local missing=()
  for tool in curl tar sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
  done
  [[ "${#missing[@]}" -eq 0 ]] ||
    die "missing required tool(s): ${missing[*]}"
}

# Read one field out of the manifest. macOS has plutil; Linux has no JSON parser
# it can count on, so this tries the good options and keeps a pure-shell
# fallback for a minimal box with neither. The fallback flattens the document
# and matches within one artifact's braces, which holds because the manifest's
# artifact objects are flat — every field we read is a string.
#
# An absent key is an empty answer, never a failure: under `set -e`,
# `url="$(manifest_field ...)"` returning non-zero would kill the script
# silently instead of reaching the "no build published yet" message below.
# grep exits 1 when it matches nothing, so the fallback pipeline needs saying
# so explicitly.
manifest_field() {
  local file="$1" key="$2" field="$3"

  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$key" --arg f "$field" '.artifacts[$k][$f] // empty' "$file" 2>/dev/null || true
    return 0
  fi

  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))
print(d.get("artifacts",{}).get(sys.argv[2],{}).get(sys.argv[3],"") or "")' \
      "$file" "$key" "$field" 2>/dev/null || true
    return 0
  fi

  { tr -d ' \n\t' < "$file" \
    | grep -o "\"$key\":{[^}]*}" \
    | grep -o "\"$field\":\"[^\"]*\"" \
    | head -1 \
    | sed 's/.*:"//; s/"$//'; } || true
  return 0
}

# pick_build <builds.json> <platform key> <tag or empty> — prints
# "url sha256 version" for that build, or the newest of either channel when no
# tag is given; prints nothing when there is no such build. Versions order as
# the updaters order them: vX.Y.Z-dev.N below vX.Y.Z.
pick_build() {
  local file="$1" key="$2" want="$3"
  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$key" --arg want "$want" '
      def order: capture("^v(?<a>[0-9]+)\\.(?<b>[0-9]+)\\.(?<c>[0-9]+)(-dev\\.(?<n>[0-9]+))?$")
        | [(.a|tonumber), (.b|tonumber), (.c|tonumber), (if .n then 0 else 1 end), ((.n // "0")|tonumber)];
      [(.prod // [])[], (.dev // [])[]]
      | map(.artifacts[$k] // empty)
      | map(select((.version | type) == "string" and (.url | type) == "string" and (.sha256 | type) == "string"))
      | map(select(.version | test("^v[0-9]+\\.[0-9]+\\.[0-9]+(-dev\\.[1-9][0-9]*)?$")))
      | if $want != "" then map(select(.version == $want)) else . end
      | sort_by(.version | order) | last // empty
      | "\(.url) \(.sha256) \(.version)"' "$file" 2>/dev/null || true
    return 0
  fi
  python3 - "$file" "$key" "$want" <<'PY' 2>/dev/null || true
import json, re, sys
data = json.load(open(sys.argv[1])); key, want = sys.argv[2], sys.argv[3]
pat = re.compile(r"^v(\d+)\.(\d+)\.(\d+)(?:-dev\.([1-9]\d*))?$")
def order(v):
    m = pat.match(v); a, b, c, n = m.groups()
    return (int(a), int(b), int(c), 0 if n else 1, int(n or 0))
arts = [m.get("artifacts", {}).get(key) for m in data.get("prod", []) + data.get("dev", [])]
arts = [a for a in arts if isinstance(a, dict) and all(isinstance(a.get(f), str) for f in ("version", "url", "sha256"))]
arts = [a for a in arts if pat.match(a["version"]) and (not want or a["version"] == want)]
if arts:
    a = max(arts, key=lambda a: order(a["version"]))
    print(a["url"], a["sha256"], a["version"])
PY
}

# set_dev_channel — what `anton --channel dev` does, written directly so it
# works whatever build was just installed.
set_dev_channel() {
  local dir="${ANTON_HOME:-$HOME/.anton}/config"
  mkdir -p "$dir" && printf 'dev\n' > "$dir/update-channel" &&
    note "channel set to dev: anton --update offers dev builds too (anton --channel prod to stop)"
}

# pick_companion <builds.json> <key> <its version> <other key> — prints
# "url sha256 version" for the other key's artifact in the newest build whose
# <key> artifact is that version: the desktop window that went out beside the
# server picked by pick_build. Nothing when that build carries none.
pick_companion() {
  local file="$1" key="$2" version="$3" other="$4"
  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$key" --arg v "$version" --arg o "$other" '
      def order: capture("^v(?<a>[0-9]+)\\.(?<b>[0-9]+)\\.(?<c>[0-9]+)(-dev\\.(?<n>[0-9]+))?$")
        | [(.a|tonumber), (.b|tonumber), (.c|tonumber), (if .n then 0 else 1 end), ((.n // "0")|tonumber)];
      [(.prod // [])[], (.dev // [])[]]
      | map(select((.version | type) == "string"
                   and (.version | test("^v[0-9]+\\.[0-9]+\\.[0-9]+(-dev\\.[1-9][0-9]*)?$"))
                   and .artifacts[$k].version == $v))
      | sort_by(.version | order) | last // empty
      | .artifacts[$o] // empty
      | select((.url | type) == "string" and (.sha256 | type) == "string")
      | "\(.url) \(.sha256) \(.version // "")"' "$file" 2>/dev/null || true
    return 0
  fi
  python3 - "$file" "$key" "$version" "$other" <<'PY' 2>/dev/null || true
import json, re, sys
data = json.load(open(sys.argv[1])); key, version, other = sys.argv[2], sys.argv[3], sys.argv[4]
pat = re.compile(r"^v(\d+)\.(\d+)\.(\d+)(?:-dev\.([1-9]\d*))?$")
def order(v):
    a, b, c, n = pat.match(v).groups()
    return (int(a), int(b), int(c), 0 if n else 1, int(n or 0))
builds = [m for m in data.get("prod", []) + data.get("dev", [])
          if isinstance(m, dict) and isinstance(m.get("version"), str) and pat.match(m["version"])
          and (m.get("artifacts", {}).get(key) or {}).get("version") == version]
if builds:
    a = max(builds, key=lambda m: order(m["version"])).get("artifacts", {}).get(other)
    if isinstance(a, dict) and isinstance(a.get("url"), str) and isinstance(a.get("sha256"), str):
        print(a["url"], a["sha256"], a.get("version") or "")
PY
}

# fetch_verified <url> <sha256 or empty> <dest> — downloads it and checks the
# SHA256. Prints nothing on stdout; dies on any failure.
fetch_verified() {
  local url="$1" sha="$2" dest="$3"
  info "Downloading ${url##*/}"
  curl -fL --progress-bar "$url" -o "$dest" ||
    die "download failed: $url"

  # Nothing about this download is signed, so the checksum is the only
  # integrity check standing between the release and your $HOME. A mismatch is
  # fatal rather than a warning.
  if [[ -n "$sha" ]]; then
    info "Verifying checksum"
    local got
    got="$(sha256sum "$dest" | awk '{print $1}')"
    [[ "$got" == "$sha" ]] || die "checksum mismatch — refusing to install.
    expected $sha
    got      $got"
    note "sha256 ok"
  else
    note "no sha256 is published for ${url##*/} — skipping verification"
  fi
}

# unpack_installer <tarball> <dir> <installer name> — prints the installer's path.
unpack_installer() {
  local tarball="$1" dir="$2" name="$3" installer
  mkdir -p "$dir"
  tar -xzf "$tarball" -C "$dir" || die "could not unpack ${tarball##*/}"
  installer="$(find "$dir" -maxdepth 2 -name "$name" -type f | head -1)"
  [[ -n "$installer" ]] ||
    die "${tarball##*/} carries no $name. Unpack it yourself and follow its README."
  printf '%s\n' "$installer"
}

main() {
  trap cleanup EXIT

  # This script's own flags are taken out; the rest go to the server installer.
  local want_dev=0 want_version="" desktop="auto" worker=0 pass=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dev)      want_dev=1; shift ;;
      --version)  [[ -n "${2:-}" ]] || die "--version needs a build, e.g. --version v1.8.7-dev.3"
                  want_version="$2"; shift 2 ;;
      --desktop)  desktop="yes"; shift ;;
      --headless) desktop="no"; shift ;;
      # A worker has no server on its machine for a window to show.
      --worker-only) worker=1; pass+=("$1"); shift ;;
      --full)     worker=-1; pass+=("$1"); shift ;;
      *)          pass+=("$1"); shift ;;
    esac
  done
  [[ "$want_dev" -eq 0 || -z "$want_version" ]] || die "--dev and --version pick a build each; pass one"

  require_linux
  # Re-running it on a worker-only install keeps it one (install-anton.sh reads
  # the same file), so no window either, unless --full makes it whole.
  if [[ "$worker" -eq 0 && "$(cat "${ANTON_INSTALL_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/anton}/INSTALL_MODE" 2>/dev/null || true)" == worker ]]; then
    worker=1
  fi
  if [[ "$worker" -eq 1 ]]; then
    [[ "$desktop" != "yes" ]] || die "--desktop and --worker-only: a worker has no server on its machine for a window to show."
    desktop="no"
  fi

  # The window is built for x86-64 only.
  local key="linux-x86" desktop_key="linux-desktop-x86"
  if [[ "$(uname -m)" == "aarch64" ]]; then
    key="linux-arm64"
    if [[ "$desktop" == "yes" ]]; then
      die "the desktop window is published for x86-64 only — re-run with --headless for the server alone."
    fi
    [[ "$desktop" == "no" ]] || desktop="unpublished"
  fi
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/anton-install.XXXXXX")"

  # The server and, beside it, the window from the same build.
  local url sha version durl="" dsha="" dversion=""
  if [[ "$want_dev" -eq 1 || -n "$want_version" ]]; then
    command -v jq >/dev/null 2>&1 || command -v python3 >/dev/null 2>&1 ||
      die "--dev and --version read the build list, which needs jq or python3."
    info "Reading the build list"
    curl -fsSL "$BUILD_LIST_URL" -o "$WORK/builds.json" ||
      die "could not fetch the build list at $BUILD_LIST_URL"
    read -r url sha version <<<"$(pick_build "$WORK/builds.json" "$key" "$want_version")" || true
    if [[ -z "${url:-}" ]]; then
      [[ -n "$want_version" ]] && die "no $key build $want_version in the build list.
    It keeps every prod release and the ten newest dev builds; a dev build that
    rebuilt only the app has no $key build of its own."
      die "the build list has no $key build."
    fi
    read -r durl dsha dversion <<<"$(pick_companion "$WORK/builds.json" "$key" "$version" "$desktop_key")" || true
  else
    info "Reading the release manifest"
    curl -fsSL "$MANIFEST_URL" -o "$WORK/releases.json" ||
      die "could not fetch the release manifest at $MANIFEST_URL"
    url="$(manifest_field "$WORK/releases.json" "$key" url)"
    sha="$(manifest_field "$WORK/releases.json" "$key" sha256)"
    version="$(manifest_field "$WORK/releases.json" "$key" version)"
    durl="$(manifest_field "$WORK/releases.json" "$desktop_key" url)"
    dsha="$(manifest_field "$WORK/releases.json" "$desktop_key" sha256)"
    dversion="$(manifest_field "$WORK/releases.json" "$desktop_key" version)"
  fi
  [[ -n "$url" ]] || die "the manifest publishes no build for $key yet."

  # Decided before anything is installed, so an explicit --desktop that cannot
  # be honoured stops here rather than after the server is in.
  if [[ "$desktop" == "auto" ]]; then
    if [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]] \
       || [[ -x "${XDG_DATA_HOME:-$HOME/.local/share}/anton-desktop/anton-desktop" ]]; then
      desktop="yes"
    else
      desktop="no"
    fi
    if [[ "$desktop" == "yes" && -z "${durl:-}" ]]; then
      note "no desktop window is published for this build — installing the server only"
      desktop="unpublished"
    fi
  elif [[ "$desktop" == "yes" && -z "${durl:-}" ]]; then
    die "no desktop window is published for this build yet — re-run with --headless for the server alone."
  fi

  note "$key · ${version:-unknown version}"
  fetch_verified "$url" "$sha" "$WORK/anton.tar.gz"
  info "Unpacking"
  local installer
  installer="$(unpack_installer "$WORK/anton.tar.gz" "$WORK/server" install-anton.sh)"

  # stdin is redirected because this script is usually itself being read from a
  # pipe: a child that read stdin would eat the bytes of the script still to
  # come. The installer asks its one question on /dev/tty precisely so that
  # closing stdin here does not cost it the ability to ask.
  info "Running the bundled installer"
  bash "$installer" ${pass[@]+"${pass[@]}"} </dev/null

  if [[ "$want_dev" -eq 1 || "$version" == *-dev.* ]]; then
    set_dev_channel
  fi

  if [[ "$desktop" == "yes" ]]; then
    echo
    note "$desktop_key · ${dversion:-unknown version}"
    fetch_verified "$durl" "$dsha" "$WORK/anton-desktop.tar.gz"
    info "Unpacking"
    installer="$(unpack_installer "$WORK/anton-desktop.tar.gz" "$WORK/desktop" install-anton-desktop.sh)"
    info "Installing the desktop window"
    bash "$installer" </dev/null
  elif [[ "$desktop" == "no" && "$worker" -ne 1 ]]; then
    note "Headless install: no desktop window. To add one on a desktop, re-run with --desktop."
  fi
}

main "$@"
