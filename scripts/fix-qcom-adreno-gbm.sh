#!/bin/bash
#
# fix-qcom-adreno-gbm.sh -- one-shot recovery for the *confirmed* real-world
# trigger of login-loop cause #1 on Qualcomm Adreno (KGSL) ARM64 boards:
#
#   Installing a package that pulls in `libgbm-msm` (the msm_gbm.so GBM backend)
#   and swaps the Adreno GPU driver (qcom-adreno-cl1 -> qcom-adreno1 /
#   qcom-adreno-dev). After that the Xorg session's glamor fails with:
#       (EE) modeset(0): Failed to create pixmap
#       (EE) failed to create screen resources
#   and the desktop drops back to the login screen (or goes black).
#
# This script reverses that change atomically: it restores qcom-adreno-cl1 and
# removes libgbm-msm + qcom-adreno1 + qcom-adreno-dev (and weston, which rides
# along). Camera/GPU packages that depend on qcom-adreno-cl1 stay satisfied
# because the restored package provides the same files.
#
# Usage (from a TTY -- Ctrl+Alt+F3 -- or any shell):
#   sudo bash scripts/fix-qcom-adreno-gbm.sh
#
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "Please run with sudo:  sudo bash scripts/fix-qcom-adreno-gbm.sh" >&2
    exit 1
fi

if ! dpkg -l libgbm-msm 2>/dev/null | grep -q '^ii'; then
    echo "libgbm-msm is not installed -- this specific trigger does not apply."
    echo "Use scripts/diagnose.sh to identify the cause instead."
    exit 0
fi

echo "==> Reversing the libgbm-msm / Adreno-driver swap atomically..."
apt-get update || true

# Install the working driver variant while removing the breaking packages.
# 'pkg-' removes; a plain name installs. One transaction = clean conflict resolution.
apt-get install -y \
    qcom-adreno-cl1 \
    libgbm-msm- \
    qcom-adreno1- \
    qcom-adreno-dev- \
    ros-jazzy-qrb-ros-colorspace-convert- \
    ros-jazzy-qrb-colorspace-convert-lib- \
    weston- \
    weston-autostart-

echo "==> Removing orphaned dependencies..."
apt-get autoremove --purge -y

echo "==> Result -- Adreno / GBM package state:"
dpkg -l | grep -Ei 'qcom-adreno|libgbm' | awk '{print $1, $2, $3}' || true
echo "==> GBM backends present (msm_gbm.so should be gone):"
ls -1 /usr/lib/*/gbm/ 2>/dev/null || echo "(none)"

echo "==> Restarting the display manager..."
systemctl restart gdm3

cat <<'EOF'

Done. Log in normally.

NOTE: this removes ros-jazzy-qrb-ros-colorspace-convert, because in its current
packaging it forces the incompatible libgbm-msm / qcom-adreno1 stack. Until that
packaging is fixed upstream, reinstalling it will re-break the desktop. If you
must use it, do so on a headless/Wayland-only setup, or pin libgbm-msm to stay
uninstalled:  see README "Preventing a recurrence".
EOF
