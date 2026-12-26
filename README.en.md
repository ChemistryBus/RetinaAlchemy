<p align="right"><a href="README.md"><img src="https://img.shields.io/badge/中文-README-2f81f7?style=flat-square" alt="中文"></a></p>

<div align="center">

<img src="docs/icon-128.png" width="96" alt="RetinaAlchemy">

# RetinaAlchemy

**Enable true native HiDPI for all external displays on Apple Silicon Macs**

<p>No blur · No sudo · No SIP tweaks · Zero residue · Free & open source · Bilingual UI</p>
<p><strong>v0.5.1 — mode list follows the same rules as SwitchResX · more reliable restore at startup · system helper</strong></p>

<p>
  <a href="https://github.com/ChemistryBus/RetinaAlchemy/releases"><img src="https://img.shields.io/github/v/release/ChemistryBus/RetinaAlchemy?color=blue&cacheSeconds=300" alt="release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="MIT"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-lightgrey" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-blue" alt="Apple Silicon">
</p>

</div>

---

**In one sentence**: Apple is stingy with HiDPI on **all external displays** of Apple Silicon Macs — non-4K panels get none at all, and 4K panels only get the standard ladder with no brightness control. RetinaAlchemy makes macOS re-identify the display and unlocks every HiDPI mode of its **native rendering pipeline** — then turns the whole thing into set-and-forget.

## What it is

Not a virtual display, not mirroring, and it never touches system files. It hands macOS a "virtual EDID" at runtime through the IOKit IOAVService interface (containing **the display's own, unmodified data** — nothing forged), and macOS instantly treats the display as high-resolution — rendered through the exact same native pipeline as a Retina built-in display.

**The pain it solves**: BetterDisplay offers high-res desktops but via virtual-screen mirroring (blurry); SwitchResX's own documentation states HiDPI on Apple Silicon is limited to 4K external displays; the old EDID-override-file trick is dead on Apple Silicon. RetinaAlchemy is currently the **only free, open-source solution delivering native-pipeline HiDPI management for all external displays on Apple Silicon** — full HiDPI unlock on non-4K panels, brightness control and display automation on 4K ones.

**What it is not**: not a virtual-mirroring tool; it never modifies system files (the optional system helper only performs run-time injection); it does not manage built-in displays (Retina screens already have full HiDPI); it never connects to the network or collects data.

## Features

- **One-click HiDPI unlock**: EDID backed up automatically before injection; revert = one button or a reboot, zero residue
- **Background auto-pilot**: unlocks and restores your remembered mode at boot, cable re-plug and wake (user-level LaunchAgent, no root);
  modes you added are retried patiently while the system is still building its mode list, and **your settings are never discarded**
- **Per-display mode memory**: remembers your chosen mode keyed by display serial number; multi-monitor setups never interfere
- **Menu = actual resolutions**: every number is the real desktop size (what it "looks like"), following the same
  rules as SwitchResX's list — HiDPI (Retina) modes carry a “HiDPI” tag and plain modes are listed too; the list
  stops at the largest resolution the display can show (e.g. 3840×2160 for a 2K panel with a 4K input);
  several refresh rates of one size are grouped in a submenu
- **System helper (optional)**: creates HiDPI modes the system doesn't offer (e.g. HiDPI 1600×1000 on a 1920×1200 panel) —
  one password prompt to install, never resident, fully removed when unticked
- **External display brightness**: VESA DDC/CI standard (USB-C / DisplayPort displays), slider control + auto-restore on wake
- **Per-display targeted management**: multi-monitor safe — each display is injected and remembered independently
- **Programmatic self-check & repair**: one-tap health audit of every external display with automatic repair
- **Bilingual UI**: Chinese / English, follows system language or manual switch
- **CLI tools**: `gen-edid` (EDID parsing/variants/brightness), `force-edid`, `set-mode` and more

## Install

Requires an **Apple Silicon Mac** (Intel is not supported — see FAQ) and macOS 13+.

Grab the latest `RetinaAlchemy-x.y.z.dmg` from the [Releases page](../../releases) and drag the app into your Applications folder.

> If macOS says the developer can't be verified on first launch: right-click the app → Open (only needed once).

## 30-second start

1. A display icon appears in the menu bar — click it
2. If your external display shows "only 1x modes", press **"Enable HiDPI"** (a 1–2 s black flash is normal renegotiation)
3. Pick your favourite mode under **"Switch scaling mode"** — it's remembered automatically
4. In Settings, turn on **"Background auto-pilot"** and **"Launch at login"** — from then on, everything is automatic

**Undo everything**: press "Restore original display identity" in the panel, or just reboot. Uninstall = untick “System helper” and “Background auto-enable” (one password prompt; the helper files are deleted) + delete the app + `~/Library/Application Support/RetinaAlchemy/`.

## How it works

1. macOS decides whether a display "deserves" HiDPI based on the **EDID** — the identity card the monitor reports at power-on
2. On Apple Silicon, display negotiation is handled by the **DCP coprocessor** — the old trick of dropping EDID override files into system folders is completely dead there (hence this app is Apple Silicon-only; on Intel Macs the classic EDID-override route still works).
3. RetinaAlchemy calls IOKit's `IOAVServiceSetVirtualEDIDMode` to hand the system a "virtual identity" (the display's own original data), and macOS unlocks every HiDPI mode — rendered through the **native pipeline**
4. The injection lives only in memory — which is why **automatic re-injection at login** is one of this tool's core features

```
[Without RetinaAlchemy: a non-4K panel]

  Display
    │  reports its EDID (1920×1200, "I'm a plain panel")
    ▼
  DCP (the display coprocessor on Apple Silicon)
    │
    ▼
  macOS: 1x modes only → enlarged text looks blurry

[With RetinaAlchemy]

  Display
    │  reports its EDID
    ▼
  RetinaAlchemy ── hands over a "virtual EDID" (the display's own original data) ──┐
    │                                                                           │
    │                                                                           ▼
    │                                                            DCP now treats it as a HiDPI panel
    │                                                                           │
    ▼                                                                           ▼
  remembers the mode you pick                                       macOS: every HiDPI mode is offered
                                                                                │
                                                                                ▼
                                                            drawn at 2× pixels, then scaled to the panel
                                                            (the same rendering pipeline as a Retina built-in display)

  Note: the injection lives in memory only and is gone after a restart —
        so RetinaAlchemy redoes it automatically at login and on re-plug.
```

For modes the system does not offer, one extra step goes through the system helper:

```
[For a mode the system does not offer]

  You click "Add a mode the system lacks" in the menu
    │
    ▼
  RetinaAlchemy builds an EDID with a modified preferred timing
    │
    ▼
  System helper (runs as administrator; woken on demand, never resident)
    │  submits it as root
    │  note: the system ignores the same request from a normal user process
    ▼
  macOS rebuilds its mode list and the new mode appears
    │
    ▼
  RetinaAlchemy verifies the mode is really there → switches to it and remembers it
    │
    ▼
  restored automatically after a restart / re-plug
```

## Technical limitations

- macOS hides HiDPI modes by default; enumerating them requires the `kCGDisplayShowDuplicateLowResolutionModes` option
- A few seconds after you leave the "native top mode", macOS rebuilds the mode table — the app tells you and restores your choice automatically
- Virtual-EDID modes must NOT be handed to macOS's own "remember resolution" persistence (it mis-reads them as 1x on replay) — mode memory is managed by the app itself
- **Ladder gaps**: Apple's mode-generation algorithm doesn't generate every intermediate size for some 16:10 panels (e.g. the 1600×1000 mode on a 1920×1200 panel) — a platform black box that affects every tool in this space. For arbitrary custom sizes, create one with SwitchResX and RetinaAlchemy will **automatically remember and manage it**
- **Brightness**: VESA DDC/CI standard channel; works over USB-C / DisplayPort, but **HDMI connections on Apple Silicon usually don't pass DDC through** (an industry-wide limitation, not an app defect)

## FAQ

**Q: Is it safe? What does it actually change?**
The injection lives in memory only: no system files touched, no kernel extensions, no sudo, no SIP changes. Undo = one button or a reboot. Uninstall = delete the app + one settings folder.

**Q: Why isn't it on the Mac App Store?**
The App Store bans private APIs — and on Apple Silicon, unlocking HiDPI is **only** possible through a private API (a constraint shared by every tool in this space). This project ships via GitHub / its website and stays **free forever**.

**Q: How is it different from BetterDisplay?**
BetterDisplay uses "virtual display + mirroring" — the image gets blurry. RetinaAlchemy renders natively, with the same pipeline as a Retina built-in display. It's also free, open source, bilingual, and focused on clarity management.

**Q: How does it relate to SwitchResX?**
Complementary, not competing. Since v0.5.0 RetinaAlchemy ships its own system helper to add modes the OS lacks and restore them automatically; custom modes created by SwitchResX are likewise **automatically recognized and remembered** and brought into unified automation. You can also use RetinaAlchemy alone — standard HiDPI unlock and switching depends on nothing else.

**Q: My display is 2K / 1080p / 4K — can I use it?**
Yes — tested on 1920×1200 and 2560×1440 panels. Non-4K panels are the core scenario (full HiDPI unlock); 4K panels get **brightness control, mode memory and automation**.

**Q: Does it work on Intel Macs?**
No. Intel Macs don't negotiate displays through the DCP coprocessor, so this app's core interface doesn't exist there. Intel users can use classic EDID-override solutions (e.g. one-key-hidpi) — those still work on Intel.

**Q: Could it break my monitor?**
The injected EDID is the display's **own** (zero modification), backed up before injection. If anything looks wrong: re-plug the cable and everything is back.

## Disclaimer

This project is provided "as is", without warranty of any kind. `IOAVServiceSetVirtualEDIDMode` is an undocumented API and may change or break in future macOS releases. This project is not affiliated with Apple Inc. Use at your own risk.

## Development

```bash
make          # build everything (app + CLI tools)
make app      # menu bar app only
make tools    # CLI tools only
make clean    # remove build products
```

```
app/Sources/RetinaAlchemy/    SwiftUI menu bar app (UI + core logic)
app/Sources/CAVService/       IOKit API bridge declarations (C header)
tools/                        CLI tool sources
docs/                         research notes and documents
scripts/                      icon / release helper scripts
```

Issues and PRs are welcome; please match the existing code style.

## Acknowledgments

The core development and debugging of this project was done in pair-programming with **ZCode**, a GLM-powered coding agent — from technical verification and reverse-style experiments to engineering and release.

## License

[MIT](LICENSE) © 2026 ChemistryBus
