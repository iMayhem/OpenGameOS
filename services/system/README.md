# OpenGame OS — Privileged System Helper

This directory contains the small privileged helper that lets the OpenGame OS
launcher change hardware-level settings (CPU governor, GPU power profile,
backlight, NVIDIA TDP) without running the entire launcher as root.

---

## Why a helper script instead of running as root?

Running a full GUI launcher as root is a serious security anti-pattern:

| Problem | Running launcher as root | Helper approach |
|---------|--------------------------|-----------------|
| Attack surface | Every bug in the launcher is a root exploit | Only the ~150-line helper runs as root |
| Scope | Entire Python process | Exactly four whitelisted sysfs writes |
| Input validation | None (caller controls all paths) | Strict allowlist enforced before any write |
| Principle of least privilege | Violated | Satisfied |

The helper is a deliberately tiny bash script. Its only job is to:

1. Receive one command and one argument.
2. Validate the argument against a hard-coded allowlist.
3. Write to the appropriate sysfs path.
4. Print `OK: …` or `ERROR: …` and exit.

Nothing else. No shell evaluation, no dynamic paths, no network access.

---

## Files

| File | Installed to | Purpose |
|------|-------------|---------|
| `ogos-system-helper` | `/usr/local/bin/ogos-system-helper` | The privileged helper binary |
| `ogos.rules` | `/usr/share/polkit-1/rules.d/10-ogos.rules` | polkit rule (pkexec path) |
| `ogos.sudoers` | `/etc/sudoers.d/ogos` | sudo drop-in (sudo path) |
| `install-helper.sh` | *(run manually)* | One-shot installer |

---

## Commands

### `cpu-governor <governor>`

Writes the requested scaling governor to every
`/sys/devices/system/cpu/cpu*/cpufreq/scaling_governor` path found on the system.

Allowed values: `performance` `powersave` `schedutil` `ondemand`

```OpenGame OS/services/system/ogos-system-helper#L44-69
  cpu-governor)
    ...
```

### `gpu-profile <profile>`

Writes the AMD DPM performance level to every
`/sys/class/drm/card*/device/power_dpm_force_performance_level` path.

Allowed values: `auto` `high` `low`

Non-AMD systems (e.g. NVIDIA-only) will silently succeed with a note that no
paths were found — the launcher treats this as a no-op.

### `backlight <percent>`

Finds the first writable entry under `/sys/class/backlight/`, reads its
`max_brightness`, converts the 0–100 percent to a raw value, and writes it to
`brightness`.

### `gpu-tdp <watts>`

Calls `nvidia-smi -pl <watts>` to set the NVIDIA GPU power limit. Requires
NVIDIA drivers. The watt value is capped to 1–500 W as a safety guard.

---

## How polkit works

[polkit](https://www.freedesktop.org/software/polkit/docs/latest/) is the
standard Linux mechanism for allowing unprivileged processes to perform
privileged actions in a controlled way.

When the launcher calls:

```OpenGame OS/services/system/ogos-system-helper#L1-1
pkexec /usr/local/bin/ogos-system-helper cpu-governor performance
```

polkit checks `/usr/share/polkit-1/rules.d/10-ogos.rules`. Our rule says:

> If the program being executed is exactly `/usr/local/bin/ogos-system-helper`
> **and** the caller is in the `ogos` group (or is at an active local
> session), grant the action — **no password prompt**.

The `10-` prefix gives this rule a lower number than the default
`org.freedesktop.policykit.exec` rule (which would pop up an
authentication dialog), so ours wins.

### Fallback: sudo

If `pkexec` is unavailable (e.g. older embedded distros), the launcher
automatically retries with `sudo`. The `ogos.sudoers` drop-in covers this:

```OpenGame OS/services/system/ogos.sudoers#L13-13
%ogos ALL=(root) NOPASSWD: /usr/local/bin/ogos-system-helper
```

Only the exact binary path is allowed — no wildcards.

---

## Installation

```OpenGame OS/services/system/install-helper.sh#L1-10
#!/usr/bin/env bash
# OpenGame OS — Privileged Helper Installer
```

Run once from the project root (requires root / sudo):

```OpenGame OS/services/system/install-helper.sh#L7-7
#   sudo bash install-helper.sh [--uninstall]
```

The installer will:

1. Copy `ogos-system-helper` → `/usr/local/bin/` (mode `0755`, owned by root).
2. Copy `ogos.rules` → `/usr/share/polkit-1/rules.d/10-ogos.rules`.
3. Validate `ogos.sudoers` with `visudo -c`, then copy to `/etc/sudoers.d/ogos` (mode `0440`).
4. Create the `ogos` system group (if not present).
5. Add the calling user (`$SUDO_USER`) to the `ogos` group.

> **Note:** Group membership takes effect on the **next login**.  
> You can apply it immediately in the current shell with `newgrp ogos`.

To remove all installed files:

```OpenGame OS/services/system/install-helper.sh#L46-51
if [[ "${1:-}" == "--uninstall" ]]; then
    require_root
    info "Removing OpenGame OS helper files…"
    rm -f "$HELPER_DST"
    rm -f "$RULES_DST"
    rm -f "$SUDOERS_DST"
```

---

## Security notes

* The helper is owned by `root:root` and mode `0755` — it cannot be replaced by
  a non-root user.
* sudoers mode `0440` — readable by root only, preventing tampering.
* All argument values are checked against a **hard-coded allowlist** before
  any sysfs write; no shell evaluation of user input occurs.
* The polkit rule is scoped to the exact binary path — a symlink or renamed
  binary will not match.
* The sudoers rule is similarly scoped to the exact binary path with no
  wildcard arguments.
