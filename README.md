# Linux Login Loop Recovery (GDM / Xorg)

Practical recovery guide and scripts for the **GNOME login loop**: you enter your
password, the screen goes black for a second, and you're dropped right back at
the login screen.

This was written after fixing the loop on a Qualcomm Adreno ARM64 board, but the
symptom is generic. The same loop shows up on many Linux desktops (Intel, AMD,
NVIDIA, ARM SoCs) whenever the user session's display server can't start. The
underlying cause is almost always one of a handful of things, listed below.

---

## Symptom

- The GDM greeter (login screen) appears normally.
- After entering correct credentials, the desktop flashes/blanks and returns to
  the login screen.
- A TTY (`Ctrl`+`Alt`+`F3`) still works, so the machine itself is fine.

The tell-tale signature in the logs is the **user session's X server dying right
after it starts**, while the greeter keeps running:

```
/usr/libexec/gdm-x-session[...]: (EE) Failed to create pixmap
/usr/libexec/gdm-x-session[...]: (EE) failed to create screen resources
gdm3[...]: GdmDisplay: Session never registered, failing
```

(The exact `(EE)` line varies by cause — see below.)

---

## Quick diagnosis

From a TTY (`Ctrl`+`Alt`+`F3`):

```bash
sudo bash scripts/diagnose.sh
```

It collects the four things that identify the cause:

1. The fatal `(EE)` line from `~/.local/share/xorg/Xorg.*.log` and the GDM journal.
2. Recent `apt`/`dpkg` history (did a package change right before it broke?).
3. Free space and ownership of your home directory.
4. The installed GPU userspace driver / GBM backend packages.

---

## Possible underlying causes and fixes

| # | Underlying cause | How it looks in the logs | Fix |
|---|------------------|--------------------------|-----|
| 1 | **GPU userspace driver / GBM backend conflict** — a package update swapped or added an incompatible GL/EGL/GBM library (e.g. a vendor GBM backend the X server's *glamor* can't use for scanout, or two conflicting driver variants). | `(EE) ... Failed to create pixmap`, `failed to create screen resources`, or `glamor` / `EGL` / `GBM` errors. `MESA: ... get-param failed` if the wrong backend is forced. | Revert the offending package change (restore the previously-working GPU driver). See `scripts/fix-gpu-driver-conflict.sh`. |
| 2 | **Full or quota-exceeded home partition** — the session can't write `~/.Xauthority`, `~/.local`, dconf, etc. | `No space left on device`, session never registers. | Free space: `df -h ~`; delete caches, logs, or grow the partition. |
| 3 | **Wrong ownership / permissions on `$HOME`** — e.g. files owned by root after a `sudo` mishap. | `Could not write/open ... Permission denied` for `~/.Xauthority` or `~/.cache`. | `sudo chown -R "$USER:$USER" "$HOME"`. |
| 4 | **Corrupt per-user config** — a bad `~/.config` (dconf, GNOME extension, keyring). | Session starts then immediately exits; works for a fresh user. | Move config aside: `mv ~/.config ~/.config.bak` (or just `~/.config/dconf`, `~/.config/monitors.xml`). |
| 5 | **Proprietary driver / kernel mismatch** (classic on NVIDIA) — driver built for a different kernel after an update. | `(EE) NVIDIA ... API mismatch`, `Failed to load module nvidia`. | Reinstall/rebuild the driver (`dpkg-reconfigure`, DKMS) or boot the matching kernel. |
| 6 | **Wayland vs Xorg session mismatch** — one backend works, the selected one doesn't. | Greeter on one backend, session crashes on the other. | Toggle `WaylandEnable` in `/etc/gdm3/custom.conf`, or pick the other session at the gear menu. |
| 7 | **Display manager / GNOME package half-upgraded** — interrupted update. | dpkg errors, missing files. | `sudo apt --fix-broken install`, `sudo dpkg --configure -a`. |

> In practice, if the loop started **right after installing or updating
> packages**, cause #1 (or #5/#7) is by far the most likely. The `apt` history
> in the diagnosis output usually points straight at it.

---

## The fix that prompted this repo (cause #1)

A package install pulled in a new vendor **GBM backend** and **swapped the GPU
userspace driver** for an incompatible variant. The desktop's Xorg session could
initialize `glamor` but then failed to allocate the scanout buffer:

```
(II) modeset(0): glamor X acceleration enabled
...
(EE) modeset(0): Failed to create pixmap
(EE) failed to create screen resources
```

The fix was simply to **reverse that package transaction** and restore the
driver variant that was present when the desktop last worked:

```bash
sudo bash scripts/fix-gpu-driver-conflict.sh
```

Read the script before running — it is interactive and shows you the recent
`apt` transactions so you confirm exactly what to revert. It does **not** assume
any particular package set.

---

## Confirmed real-world trigger: `libgbm-msm` + Adreno driver swap (Qualcomm boards)

On Qualcomm Adreno (KGSL) ARM64 boards this loop is reproducibly triggered when
a package install pulls in **`libgbm-msm`** (which adds the `msm_gbm.so` GBM
backend) and **swaps the Adreno GPU driver** — removing `qcom-adreno-cl1` and
installing `qcom-adreno1` / `qcom-adreno-dev`. (The newer `qcom-adreno1` even
*Provides* `qcom-adreno-cl1`, so `apt` silently removes the working driver.)

After that change the Xorg session initializes glamor but cannot allocate the
scanout buffer:

```
(II) modeset(0): glamor X acceleration enabled on Adreno (TM) 643
(EE) modeset(0): Failed to create pixmap
(EE) failed to create screen resources
```

One-shot recovery (restores `qcom-adreno-cl1`, removes the breaking packages):

```bash
sudo bash scripts/fix-qcom-adreno-gbm.sh
```

or the equivalent single command:

```bash
sudo apt-get install -y qcom-adreno-cl1 \
  libgbm-msm- qcom-adreno1- qcom-adreno-dev- weston- weston-autostart-
sudo apt-get autoremove --purge -y
sudo systemctl restart gdm3
```

---

## Preventing a recurrence

If a package keeps dragging `libgbm-msm` back in and re-breaking the desktop,
tell `apt` never to install it:

```bash
sudo apt-mark hold libgbm-msm           # or, stronger:
echo -e 'Package: libgbm-msm\nPin: release *\nPin-Priority: -1' \
  | sudo tee /etc/apt/preferences.d/block-libgbm-msm
```

With that pin in place, any package that *hard-depends* on `libgbm-msm` simply
won't install (apt will tell you), instead of silently breaking your display.
Remove the pin (`sudo rm /etc/apt/preferences.d/block-libgbm-msm`) if you later
move to a headless or Wayland-only setup where the msm GBM backend is wanted.

---

## General recovery checklist

1. Get to a TTY: `Ctrl`+`Alt`+`F3`, log in.
2. Run `scripts/diagnose.sh`.
3. Match the fatal `(EE)` line and the recent `apt` history to the table above.
4. Apply the corresponding fix.
5. `sudo systemctl restart gdm3` and try logging in.
6. Still stuck? Test with a brand-new user (`sudo adduser test`) to tell apart
   a **system/GPU** problem (fails for everyone) from a **per-user config**
   problem (only fails for you).

---

## Repository layout

```
.
├── README.md
└── scripts/
    ├── diagnose.sh                 # gather the logs/state that identify the cause
    ├── fix-gpu-driver-conflict.sh  # generic: revert a breaking GPU-driver/GBM package change
    └── fix-qcom-adreno-gbm.sh      # one-shot fix for the libgbm-msm / Adreno-swap trigger
```

## License

MIT — see [LICENSE](LICENSE).
