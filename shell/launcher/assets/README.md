# OpenGame OS Launcher — Asset Requirements

This directory contains all static assets loaded by the launcher.
None of these files are strictly required — the launcher will fall back to
system fonts and procedurally-generated graphics if they are missing.
However, supplying them produces a much better-looking UI.

---

## Fonts

Place TrueType font files in `assets/fonts/`.

| Filename | Purpose | Recommended source |
|---|---|---|
| `Inter-Regular.ttf` | Body text, labels, values | [rsms/inter](https://github.com/rsms/inter/releases) |
| `Inter-Bold.ttf`    | Headings, titles, HUD numbers | Same package |

**Fallback:** If missing, Pygame will use `DejaVu Sans` (usually installed with Pygame).

---

## Images

Place PNG/JPEG image files directly in `assets/`.

### `background.png`
- **Purpose:** Full-screen background wallpaper for the home screen.
- **Recommended size:** 1920×1080 or your native resolution.
- **Format:** PNG (preferred) or JPEG.
- **Notes:** Will be scaled to fill the display automatically using `smoothscale`.
  A dark image works best (the UI uses dark colours and semi-transparent overlays).
- **Fallback:** A procedurally-generated dark gradient is drawn when absent.

### `logo.png`
- **Purpose:** The OpenGame OS logo in the top-left header bar.
- **Recommended size:** 360×96 px (displayed at 180×48).
- **Format:** PNG with transparency (RGBA).
- **Fallback:** ASCII text `⬡ OpenGame OS` is rendered in the accent colour.

### `default_cover.png`
- **Purpose:** Placeholder cover art shown when a game has no cover image.
- **Recommended size:** 420×590 px (2:3 portrait aspect ratio, same as standard box art).
- **Format:** PNG with or without transparency.
- **Design suggestion:** Dark card with the OpenGame OS logo and a controller icon in the centre.
- **Fallback:** A dark blue gradient placeholder with a `?` icon is drawn procedurally.

---

## Icons (optional, for future use)

| Filename | Purpose |
|---|---|
| `icon_steam.png`    | Source badge for Steam games |
| `icon_heroic.png`   | Source badge for Heroic / Epic / GOG games |
| `icon_android.png`  | Badge for Android (Waydroid) games |
| `icon_streaming.png`| Badge for cloud-streamed games |
| `icon_controller.png` | Controller hint icon |
| `icon_settings.png` | Settings gear icon |

Recommended size: 32×32 or 64×64 px, PNG with transparency.

---

## Audio (optional)

| Filename | Purpose |
|---|---|
| `sfx_select.ogg`   | Plays when navigating between cards |
| `sfx_launch.ogg`   | Plays when a game is launched |
| `sfx_back.ogg`     | Plays when going back to previous screen |
| `music_ambient.ogg`| Low-volume ambient loop for the home screen |

Format: OGG Vorbis (best Pygame compatibility) or WAV.
All sounds are optional — no audio is required for the launcher to function.

---

## Summary checklist

```
assets/
├── fonts/
│   ├── Inter-Regular.ttf      ← body font
│   └── Inter-Bold.ttf         ← heading / HUD font
├── background.png             ← home screen wallpaper
├── logo.png                   ← top-left brand logo
├── default_cover.png          ← missing cover placeholder
├── icon_steam.png             ← (optional) source badge
├── icon_heroic.png            ← (optional) source badge
├── icon_android.png           ← (optional) source badge
├── icon_streaming.png         ← (optional) source badge
├── sfx_select.ogg             ← (optional) navigation sound
├── sfx_launch.ogg             ← (optional) launch sound
└── music_ambient.ogg          ← (optional) background music
```

---

## Where to get free assets

- **Fonts:** https://rsms.me/inter/ (SIL Open Font License)
- **Icons:** https://feathericons.com/ or https://heroicons.com/ (MIT)
- **Wallpapers:** https://unsplash.com/ (free for any use) — pick a dark/game-themed image
- **Sounds:** https://freesound.org/ (Creative Commons)

---

## Cover art for your games

The launcher will automatically look for cover art in these locations (in order):

1. The `cover_path` field in your `~/.opengameos/games/*.json` custom game file.
2. Steam's library cache: `~/.steam/steam/appcache/librarycache/<appid>_library_600x900.jpg`
3. Heroic's image cache: `~/.config/heroic/images-cache/`
4. The `default_cover.png` fallback described above.

To add a custom cover for any game, place a JPEG/PNG image anywhere on disk
and set `"cover_path": "/full/path/to/cover.jpg"` in the game's JSON file.
