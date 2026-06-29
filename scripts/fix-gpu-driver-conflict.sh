#!/bin/bash
#
# fix-gpu-driver-conflict.sh -- recover from a GNOME/GDM login loop caused by a
# package change that swapped or added an incompatible GPU userspace driver /
# GBM backend (login-loop cause #1, and often #5/#7).
#
# Symptom in the X log:
#   (II) modeset(0): glamor X acceleration enabled
#   (EE) modeset(0): Failed to create pixmap
#   (EE) failed to create screen resources
#
# Strategy: show you the most recent apt transaction, then reverse it -- restore
# the GPU package(s) that were REMOVED and remove the one(s) that were ADDED,
# in a single atomic apt step so dependency conflicts resolve cleanly.
#
# This script is interactive and makes NO assumptions about specific package
# names; it reads them from /var/log/apt/history.log and asks you to confirm.
#
# Usage (from a TTY, Ctrl+Alt+F3):
#   sudo bash scripts/fix-gpu-driver-conflict.sh
#
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "Please run with sudo:  sudo bash scripts/fix-gpu-driver-conflict.sh" >&2
    exit 1
fi

HIST=/var/log/apt/history.log
if [[ ! -f "$HIST" ]]; then
    echo "No $HIST found; cannot auto-detect the breaking transaction." >&2
    exit 1
fi

echo "===================================================================="
echo " Most recent apt transaction (the usual suspect):"
echo "===================================================================="
awk 'BEGIN{RS="\n\n"} END{print}' "$HIST"
echo "===================================================================="
cat <<'EOF'

To reverse it, list:
  * ADDED packages to REMOVE  (these came from the "Install:" line and are the
    new, incompatible GPU/GBM bits + the app that pulled them in), and
  * REMOVED packages to RESTORE (these are on the "Remove:" line -- the driver
    variant that was present when the desktop still worked).

Tip: focus on GPU/graphics packages -- names containing things like:
  adreno, libgbm, gbm, mesa, nvidia, nouveau, glamor, weston, egl

EOF

read -r -p "Packages to REMOVE (space-separated, blank to skip): " REMOVE_PKGS
read -r -p "Packages to (re)INSTALL/restore (space-separated, blank to skip): " INSTALL_PKGS

if [[ -z "${REMOVE_PKGS}${INSTALL_PKGS}" ]]; then
    echo "Nothing entered. Aborting without changes."
    exit 0
fi

# Build a single atomic apt command: 'pkg-' removes, plain name installs.
CMD=(apt-get install -y)
for p in $INSTALL_PKGS; do CMD+=("$p"); done
for p in $REMOVE_PKGS;  do CMD+=("${p}-"); done

echo
echo "About to run:"
printf '  %s\n' "${CMD[*]}"
read -r -p "Proceed? [y/N] " ans
[[ "$ans" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }

apt-get update || true
"${CMD[@]}"

echo "==> Removing now-orphaned dependencies..."
apt-get autoremove -y

echo "==> GPU / GBM package state now:"
dpkg -l | grep -Ei "adreno|libgbm|gbm-|mesa|nvidia|nouveau" | awk '{print $1,$2,$3}' || true
echo "==> GBM backends present:"
ls -1 /usr/lib/*/gbm/ 2>/dev/null || echo "(none)"

echo "==> Restarting the display manager..."
systemctl restart gdm3

cat <<'EOF'

Done. Log in normally at the greeter.

If apt could not download a package to restore (offline), it is usually still
cached locally -- install the .deb directly:
    sudo dpkg -i /var/cache/apt/archives/<package>_<version>_*.deb
then re-run this script's remove step.
EOF
