#!/bin/bash
#
# diagnose.sh -- collect the information that identifies why a GNOME/GDM login
# loop is happening. Read-only: it changes nothing on the system.
#
# Usage (from a TTY, Ctrl+Alt+F3):
#   sudo bash scripts/diagnose.sh [username]
#
# If no username is given it defaults to the owner of the first /home/* dir.
#
set -uo pipefail

USER_NAME="${1:-$(ls /home | head -n1)}"
HOME_DIR="/home/${USER_NAME}"

section() { printf '\n========== %s ==========\n' "$1"; }

section "Target user"
echo "user=${USER_NAME}  home=${HOME_DIR}"

section "Fatal X server errors (this session's Xorg log)"
# The user-session X server logs here; the (EE) line names the cause.
for f in "${HOME_DIR}/.local/share/xorg/"Xorg.*.log; do
    [[ -e "$f" ]] || continue
    echo "--- $f"
    grep -E "\(EE\)|glamor|EGL|GBM|MESA|NVIDIA|pixmap|screen resources" "$f" | tail -n 40
done

section "GDM journal (last boot, display/session lines)"
journalctl -b --no-pager 2>/dev/null \
    | grep -E "gdm|gdm-x-session|gnome-session|Xorg|Wayland|Session never registered" \
    | tail -n 60

section "Recent apt history (did a package change right before the breakage?)"
# The most recent transactions are at the bottom of the file.
if [[ -f /var/log/apt/history.log ]]; then
    awk 'BEGIN{RS="\n\n"} {print} ' /var/log/apt/history.log | tail -n 30
else
    echo "no /var/log/apt/history.log"
fi

section "Recently changed dpkg packages (last 3 days)"
if [[ -f /var/log/dpkg.log ]]; then
    awk -v d="$(date -d '3 days ago' +%Y-%m-%d)" '$1 >= d && ($3=="install"||$3=="upgrade"||$3=="remove"){print $1, $3, $4, $5}' \
        /var/log/dpkg.log 2>/dev/null | tail -n 60
fi

section "Home directory space and ownership"
df -h "${HOME_DIR}" 2>/dev/null
echo "--- ownership of key paths (should be ${USER_NAME}, not root):"
ls -ld "${HOME_DIR}" "${HOME_DIR}/.Xauthority" "${HOME_DIR}/.cache" "${HOME_DIR}/.config" 2>/dev/null

section "GPU userspace driver / GBM backend packages"
dpkg -l 2>/dev/null | grep -Ei "mesa|libgbm|gbm-|adreno|nvidia|nouveau|i915|amdgpu|radeon|glamor" \
    | awk '{print $1, $2, $3}'
echo "--- GBM backends present:"
ls -1 /usr/lib/*/gbm/ 2>/dev/null || echo "(none)"

section "Display manager config"
grep -vE '^\s*#|^\s*$' /etc/gdm3/custom.conf 2>/dev/null || echo "no /etc/gdm3/custom.conf"

cat <<'EOF'

==========================================================================
Next: match what you see above against the table in README.md.

Most common: if the loop started right after an apt/dpkg change (see the two
history sections), and the X log shows "Failed to create pixmap" / glamor /
EGL / GBM / NVIDIA errors, it is a GPU-driver/GBM conflict (cause #1/#5).
Revert that package change -- see scripts/fix-gpu-driver-conflict.sh.
==========================================================================
EOF
