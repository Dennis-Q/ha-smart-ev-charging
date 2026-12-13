#!/usr/bin/env bash
# ha-smart-ev-charging — install / update script
#
# Usage (from your Home Assistant /config directory):
#   bash <(curl -fsSL https://raw.githubusercontent.com/Dennis-Q/ha-smart-ev-charging/main/install.sh)
#
# To install from the dev branch:
#   EV_VERSION=dev bash <(curl -fsSL https://raw.githubusercontent.com/Dennis-Q/ha-smart-ev-charging/dev/install.sh)
#
# To install a specific release tag:
#   EV_VERSION=v1.0.0 bash <(curl -fsSL https://raw.githubusercontent.com/Dennis-Q/ha-smart-ev-charging/main/install.sh)
#
# Tip: use the SSH add-on (community) to get a terminal on your HA instance.

set -euo pipefail

REPO="Dennis-Q/ha-smart-ev-charging"
VERSION="${EV_VERSION:-}"
CONFIG_DIR="$(pwd)"

# ── Colour / output helpers ───────────────────────────────────────────────────

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; RESET='\033[0m'
ok()   { echo -e "  ${GREEN}✓${RESET} $*"; }
warn() { echo -e "  ${YELLOW}⚠${RESET}  $*"; }
info() { echo -e "  ${CYAN}ℹ${RESET}  $*"; }
say()  { echo "    $*"; }
hr()   { echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"; }
ask()  { local _a; read -rp "  ? $* [y/N] " _a; [[ "${_a,,}" == "y" ]]; }

# ── Sanity checks ─────────────────────────────────────────────────────────────

if ! command -v curl &>/dev/null; then
    echo "ERROR: curl is required but not found. Install it and retry."
    exit 1
fi

if [ ! -f "${CONFIG_DIR}/configuration.yaml" ]; then
    echo "ERROR: configuration.yaml not found in $(pwd)."
    echo "Run this script from your Home Assistant config directory (/config)."
    exit 1
fi

# ── Version resolution ────────────────────────────────────────────────────────
#
# Resolution order:
#   1. EV_VERSION env var (release tag, branch name, or commit SHA)
#   2. Latest GitHub release tag
#   3. main branch

if [ -z "$VERSION" ]; then
    LATEST=$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" \
             | grep '"tag_name"' | cut -d'"' -f4 2>/dev/null || true)
    if [ -n "$LATEST" ]; then
        VERSION="$LATEST"
    else
        VERSION="main"
        warn "No releases found — installing from main branch."
        echo ""
    fi
fi

# Resolve a branch to its latest commit: sets COMMIT_SHA, COMMIT_DATE, COMMIT_MSG.
# Plain curl/grep/sed (no jq or python on a stock HA SSH add-on). Returns non-zero
# when the GitHub API is unreachable or rate-limited. grep reads a here-string, not a
# pipe: with pipefail, grep -m1 stopping early on a large response (a merge commit
# with a big diff, 100+ KB) gave printf SIGPIPE and failed the whole lookup.
resolve_commit() {
    local json
    json=$(curl -fsSL -H "Accept: application/vnd.github+json" \
           "https://api.github.com/repos/${REPO}/commits/$1" 2>/dev/null) || return 1
    COMMIT_SHA=$(grep -m1 -o '"sha": *"[0-9a-f]\{40\}"' <<<"$json" \
                 | grep -o '[0-9a-f]\{40\}') || return 1
    COMMIT_DATE=$(grep -m1 -o '"date": *"[^"]*"' <<<"$json" | cut -d'"' -f4 | cut -c1-10)
    COMMIT_MSG=$(grep -m1 -o '"message": *"\([^"\\]\|\\.\)*"' <<<"$json" \
                 | sed -e 's/^"message": *"//' -e 's/"$//' -e 's/\\n.*//' -e 's/\\"/"/g')
    [ -n "$COMMIT_SHA" ]
}

# A release tag (v...) identifies a build by itself. Anything else (dev, main, a
# commit hash) is resolved to the commit it points at and every file is downloaded
# from that exact commit: by branch name, raw.githubusercontent.com caches each file
# for a few minutes and one run could mix two commits.
COMMIT_LINE=""
if [[ "$VERSION" =~ ^v[0-9] ]]; then
    BASE_URL="https://raw.githubusercontent.com/${REPO}/${VERSION}"
    DISPLAY_REF="git ref: ${VERSION}"
elif resolve_commit "$VERSION"; then
    BASE_URL="https://raw.githubusercontent.com/${REPO}/${COMMIT_SHA}"
    DISPLAY_REF="branch : ${VERSION} @ ${COMMIT_SHA:0:7} (${COMMIT_DATE})"
    COMMIT_LINE="Commit  : ${COMMIT_MSG}"
else
    BASE_URL="https://raw.githubusercontent.com/${REPO}/${VERSION}"
    DISPLAY_REF="branch : ${VERSION} (latest commit unknown — offline, API rate limit or unknown branch)"
fi

# ── Download helper ───────────────────────────────────────────────────────────

download() {
    local src="$1" dst="$2"
    curl -fsSL "${BASE_URL}/${src}" -o "${dst}"
}

# ── Fetch project version ─────────────────────────────────────────────────────

RELEASE_VERSION=$(curl -fsSL "${BASE_URL}/VERSION" 2>/dev/null | tr -d '[:space:]' || echo "unknown")

# ── Header ────────────────────────────────────────────────────────────────────

echo ""
hr
echo "  ha-smart-ev-charging — installer"
echo "  Release : ${RELEASE_VERSION}  (${DISPLAY_REF})"
[ -n "$COMMIT_LINE" ] && echo "  ${COMMIT_LINE}"
echo "  Target  : ${CONFIG_DIR}"
hr
echo ""

# ── Project caveat ────────────────────────────────────────────────────────────

info "This project is private-use and not adapted for general distribution."
info "See README.md for required integrations (Peblar, EV brand, dynamic tariffs, ...)."
echo ""

# ── Legacy file check ─────────────────────────────────────────────────────────
# Pre-rename installs used the 'evcharging_' file prefix. If those files
# are still being LOADED by HA alongside the new 'ev_' prefix files, every
# helper / sensor is defined twice and YAML silently drops one block —
# entities then disappear at runtime with no error message.
#
# Glob matches only .yaml / .yml — renaming a legacy file to *.disabled
# (or any other extension) opts out of this check, which is the
# documented way to keep an old file around without removing it.

shopt -s nullglob
LEGACY_FILES=(
    "${CONFIG_DIR}"/packages/evcharging_*.yaml
    "${CONFIG_DIR}"/packages/evcharging_*.yml
    "${CONFIG_DIR}"/packages/evcharging/evcharging_*.yaml
    "${CONFIG_DIR}"/packages/evcharging/evcharging_*.yml
    "${CONFIG_DIR}"/lovelace/evcharging_*.yaml
    "${CONFIG_DIR}"/lovelace/evcharging_*.yml
)
shopt -u nullglob

if [ ${#LEGACY_FILES[@]} -gt 0 ]; then
    echo ""
    warn "Legacy 'evcharging_*' files from a previous install were found — these"
    warn "will CLASH with the new 'ev_*' files (duplicate entity definitions →"
    warn "YAML silently drops one block → entities disappear at runtime):"
    for f in "${LEGACY_FILES[@]}"; do
        echo "      $f"
    done
    echo ""
    warn "Either delete them, or rename them to something other than .yaml/.yml"
    warn "(e.g. *.disabled) to opt out of HA's package loader. Then re-run."
    echo ""
    echo "      # Disable (keeps the files around):"
    for f in "${LEGACY_FILES[@]}"; do
        echo "      mv \"$f\" \"$f.disabled\""
    done
    echo ""
    echo "      # Or delete:"
    for f in "${LEGACY_FILES[@]}"; do
        echo "      rm \"$f\""
    done
    echo ""
    echo "      # Also remove any stale dashboard registration in configuration.yaml"
    echo "      # (look for 'filename: lovelace/evcharging_dashboard.yaml')"
    echo ""
    echo "Aborting to avoid leaving you with a broken install."
    exit 1
fi

# ── Create directories ────────────────────────────────────────────────────────

mkdir -p "${CONFIG_DIR}/packages/ev"
mkdir -p "${CONFIG_DIR}/lovelace"

# ── Migration: old-location EV files ─────────────────────────────────────────
# Before v0.4, EV files lived directly in packages/. They now live in
# packages/ev/. If both locations exist HA loads them twice — duplicate
# entity definitions cause YAML to silently drop one block.

OLD_EV=()
for _candidate in \
    "${CONFIG_DIR}/packages/ev_generic.yaml" \
    "${CONFIG_DIR}/packages/ev_solar.yaml" \
    "${CONFIG_DIR}/packages/ev_window.yaml" \
    "${CONFIG_DIR}/packages/ev_peblar_modbus.yaml"; do
    [ -f "$_candidate" ] && OLD_EV+=("$_candidate")
done

if [ ${#OLD_EV[@]} -gt 0 ]; then
    warn "Old-location EV files found directly in packages/:"
    echo ""
    for _f in "${OLD_EV[@]}"; do
        say "  $_f"
    done
    echo ""
    warn "These will clash with packages/ev/ (HA loads both → duplicate entities)."
    echo ""
    if ask "Move them to packages/ev/ now?"; then
        for _f in "${OLD_EV[@]}"; do
            _name=$(basename "$_f")
            _dst="${CONFIG_DIR}/packages/ev/${_name}"
            if [ -f "$_dst" ]; then
                rm "$_f"
                say "  removed old ${_name} (already exists at packages/ev/)"
            else
                mv "$_f" "$_dst"
                say "  moved: ${_name} → packages/ev/"
            fi
        done
        ok "Migration complete."
    else
        warn "Skipped — HA will load files from both locations. Re-run to fix."
    fi
    echo ""
fi

# ── Core EV files — always overwrite ─────────────────────────────────────────
# Safe to overwrite on every update; no user-editable content in these files.
# All user state lives in input_* helpers, which are preserved across updates.

echo "Core files:"

CORE_FILES=(
    packages/ev/ev_compensation.yaml
    packages/ev/ev_generic.yaml
    packages/ev/ev_notifications.yaml
    packages/ev/ev_solar.yaml
    packages/ev/ev_vehicles.yaml
    packages/ev/ev_window.yaml
)

for f in "${CORE_FILES[@]}"; do
    download "$f" "${CONFIG_DIR}/${f}"
    ok "$f"
done

# Dashboard is at repo root but lands under lovelace/ in /config
download "dashboard.yaml" "${CONFIG_DIR}/lovelace/ev_dashboard.yaml"
ok "lovelace/ev_dashboard.yaml"
# The preview dashboard became the EV dashboard on 2026-12-09 (user): an old copy is no longer
# updated. Only a reminder; the file and its registration are the user's to remove.
if [ -f "${CONFIG_DIR}/lovelace/ev_dashboard_preview.yaml" ]; then
    warn "The EV preview dashboard is still installed but no longer updated:"
    say "lovelace/ev_dashboard_preview.yaml (usually /ev-preview/). Its content is now the EV Charging"
    say "dashboard. Remove its 'lovelace: dashboards:' entry from configuration.yaml and delete the"
    say "file when you no longer need it."
fi

# Record installed version (hidden file — not loaded by HA)
echo "$RELEASE_VERSION" > "${CONFIG_DIR}/packages/ev/.ev_charging_version"
ok "packages/ev/.ev_charging_version  (${RELEASE_VERSION})"

echo ""

# ── Peblar Modbus integration (optional) ──────────────────────────────────────
# If ev_peblar_modbus.yaml already exists it is safe to overwrite — the
# charger host lives in secrets.yaml (peblar_host:), not in this file.
# On first install the user must confirm the official REST integration is
# already removed before we create the file, otherwise both integrations
# fight for control and the Peblar applies the lowest limit (0 mA = no charging).

MODBUS_TARGET="${CONFIG_DIR}/packages/ev/ev_peblar_modbus.yaml"
MODBUS_NOT_INSTALLED=false
MODBUS_JUST_CREATED=false
MODBUS_SECRET_MISSING=false

echo "Peblar Modbus integration:"

if [ ! -f "$MODBUS_TARGET" ]; then
    echo ""
    warn "ev_peblar_modbus.yaml not found — Modbus control not active."
    warn "The official Peblar REST integration must be removed first;"
    warn "otherwise both compete and the charger applies the lowest limit (0 mA)."
    echo ""
    if ask "Have you already removed the official Peblar integration and restarted HA?"; then
        if ! grep -q "^peblar_host:" "${CONFIG_DIR}/secrets.yaml" 2>/dev/null; then
            MODBUS_SECRET_MISSING=true
            warn "secrets.yaml does not contain 'peblar_host'. Add it first:"
            say "    peblar_host: 192.168.1.x   # your Peblar charger's IP or hostname"
            warn "Then re-run this installer to complete Modbus activation."
        else
            download "packages/ev/ev_peblar_modbus.yaml" "$MODBUS_TARGET"
            ok "packages/ev/ev_peblar_modbus.yaml  (created)"
            MODBUS_JUST_CREATED=true
        fi
    else
        MODBUS_NOT_INSTALLED=true
        info "Skipped. See next steps below for the full activation procedure."
    fi
else
    download "packages/ev/ev_peblar_modbus.yaml" "$MODBUS_TARGET"
    ok "packages/ev/ev_peblar_modbus.yaml  (updated)"
    if ! grep -q "^peblar_host:" "${CONFIG_DIR}/secrets.yaml" 2>/dev/null; then
        MODBUS_SECRET_MISSING=true
        warn "secrets.yaml does not contain 'peblar_host'. Add:"
        say "    peblar_host: 192.168.1.x   # your Peblar charger's IP or hostname"
    fi
fi

echo ""

# ── Other Peblar Modbus files, and double file names ─────────────────────────
# Only looks and warns; changes nothing.
#   - A Peblar Modbus file that is not this project's (an own copy, an old template,
#     another name or folder): it is never updated by this installer, and next to
#     packages/ev/ev_peblar_modbus.yaml both define the same hub and entities.
#   - Two ev_*.yaml files with the same name under packages/: Home Assistant loads only
#     one of them, and which one is not obvious (an old copy in a subfolder wins).

EV_WARN=false
while IFS= read -r _f; do
    [ "$_f" = "$MODBUS_TARGET" ] && continue
    grep -q "^modbus:" "$_f" 2>/dev/null || continue
    grep -qi "peblar" "$_f" 2>/dev/null || continue
    EV_WARN=true
    warn "${_f#"${CONFIG_DIR}/"} is a Peblar Modbus file that is not this project's."
    if [ -f "$MODBUS_TARGET" ]; then
        say "It defines the charger a second time next to packages/ev/ev_peblar_modbus.yaml:"
        say "remove it, or rename it so it no longer ends in .yaml."
    else
        say "This installer does not update it, and newer features (charger unreachable,"
        say "per-phase power) need this project's packages/ev/ev_peblar_modbus.yaml."
    fi
done < <(find "${CONFIG_DIR}/packages" -type f -name '*.yaml' 2>/dev/null | sort)

for _b in $(find "${CONFIG_DIR}/packages" -type f -name 'ev_*.yaml' 2>/dev/null | sed 's|.*/||' | sort | uniq -d); do
    EV_WARN=true
    warn "More than one file named ${_b} under packages/ — Home Assistant loads only one of them:"
    find "${CONFIG_DIR}/packages" -type f -name "$_b" | sed "s|^${CONFIG_DIR}/|      |"
    say "Remove the old copy, or rename it so it no longer ends in .yaml."
done
[ "$EV_WARN" = true ] && echo ""

# ── configuration.yaml checks ─────────────────────────────────────────────────

CONF="${CONFIG_DIR}/configuration.yaml"
NEEDS_ACTION=false

if ! grep -q "include_dir_named packages" "$CONF" 2>/dev/null; then
    warn "Packages directory not included in configuration.yaml. Add:"
    echo ""
    echo "homeassistant:"
    echo "  packages: !include_dir_named packages"
    echo ""
    NEEDS_ACTION=true
fi

if ! grep -q "ev_dashboard.yaml" "$CONF" 2>/dev/null; then
    warn "Dashboard not registered in configuration.yaml. Add:"
    echo ""
    echo "lovelace:"
    echo "  dashboards:"
    echo "    ev-charging:"
    echo "      mode: yaml"
    echo "      title: EV Charging"
    echo "      icon: mdi:ev-station"
    echo "      show_in_sidebar: true"
    echo "      filename: lovelace/ev_dashboard.yaml"
    echo ""
    NEEDS_ACTION=true
fi

if ! grep -qE "^\s*- modbus" "$CONF" 2>/dev/null; then
    warn "Modbus domain not excluded from logbook in configuration.yaml."
    say "The EV charger uses Modbus for real-time current control — without this"
    say "the logbook accumulates Modbus register writes every few seconds."
    echo ""
    echo "logbook:"
    echo "  exclude:"
    echo "    domains:"
    echo "      - modbus"
    echo ""
    say "Skip this if you want Modbus service calls visible in the logbook."
    echo ""
    NEEDS_ACTION=true
fi

# ── Done ──────────────────────────────────────────────────────────────────────

hr
echo "  Done! (installed release ${RELEASE_VERSION})"
echo ""
echo "  Next steps:"
echo ""
STEP=1
if [ "$NEEDS_ACTION" = true ]; then
    echo "  ${STEP}. Update configuration.yaml (see warnings above)"
    STEP=$((STEP+1))
fi
echo "  ${STEP}. Make sure required integrations are installed and configured"
echo "     (your EV brand, Frank Energie / Entso-e, P1 meter, ...)"
STEP=$((STEP+1))
if [ "$MODBUS_NOT_INSTALLED" = true ]; then
    echo "  ${STEP}. Remove the official Peblar integration before enabling Modbus:"
    echo "     Settings → Devices & Services → Peblar → Delete"
    STEP=$((STEP+1))
fi
echo "  ${STEP}. Validate your YAML:"
echo "     Developer Tools → YAML → Check Configuration"
STEP=$((STEP+1))
echo "  ${STEP}. Restart Home Assistant:"
echo "     Settings → System → Restart → Restart Home Assistant"
STEP=$((STEP+1))
if [ "$MODBUS_NOT_INSTALLED" = true ]; then
    echo "  ${STEP}. To enable Peblar Modbus control (when ready):"
    echo "     a) Remove the official Peblar integration:"
    echo "        Settings → Devices & Services → Peblar → Delete"
    echo "     b) Restart HA, then delete any leftover unavailable peblar_* entities:"
    echo "        Developer Tools → States → search 'peblar' → delete unavailable"
    echo "     c) Add to secrets.yaml:  peblar_host: <your charger IP or hostname>"
    echo "     d) Re-run this installer — it will create ev_peblar_modbus.yaml"
    STEP=$((STEP+1))
elif [ "$MODBUS_JUST_CREATED" = true ]; then
    echo "  ${STEP}. Delete leftover entities from the removed Peblar REST integration:"
    echo "     Developer Tools → States → search 'peblar' → delete unavailable"
    STEP=$((STEP+1))
elif [ "$MODBUS_SECRET_MISSING" = true ]; then
    echo "  ${STEP}. Add peblar_host to secrets.yaml (see warning above),"
    echo "     then re-run this installer."
    STEP=$((STEP+1))
fi
echo "  ${STEP}. Run script.ev_apply_defaults:"
echo "     Developer Tools → Services → search 'ev_apply_defaults' → Call"
echo "     Sets sensible starting values for all EV helpers."
STEP=$((STEP+1))
echo "  ${STEP}. Open the EV Charging dashboard and configure to taste"
echo ""
hr
echo ""
