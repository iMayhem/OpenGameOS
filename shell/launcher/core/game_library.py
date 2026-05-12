"""
OpenGame OS — Game Library Manager

Scans for installed games from:
  1. Steam (~/.steam/steam/steamapps/)
  2. Heroic Games Launcher (~/.config/heroic/GamesConfig/)
  3. Custom games (~/.opengameos/games/*.json)

Each game is represented as a GameEntry dataclass.
The library supports saving/loading a metadata cache to avoid slow
re-scanning on every boot.
"""

from __future__ import annotations

import json
import logging
import os
import re
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Optional

log = logging.getLogger("launcher.game_library")

# ── Paths ─────────────────────────────────────────────────────────────────────
STEAM_ROOTS = [
    os.path.expanduser("~/.steam/steam"),
    os.path.expanduser("~/.local/share/Steam"),
    "/usr/share/steam",
]
HEROIC_CONFIG = os.path.expanduser("~/.config/heroic/GamesConfig")
HEROIC_LIBRARY = os.path.expanduser("~/.config/heroic/store/legendary/installed.json")
EPIC_INSTALLED = os.path.expanduser("~/.config/heroic/store/legendary/installed.json")
GOG_INSTALLED = os.path.expanduser("~/.config/heroic/GamesConfig")
CUSTOM_GAMES_DIR = os.path.expanduser("~/.opengameos/games")
CACHE_PATH = os.path.expanduser("~/.opengameos/library_cache.json")

# ── Data model ────────────────────────────────────────────────────────────────


@dataclass
class GameEntry:
    """All metadata for a single game."""

    id: str
    name: str
    launch_cmd: list[str]  # argv list to exec
    compat: str = "unknown"  # native | proton | wine | android | streaming
    cover_path: Optional[str] = None
    installed: bool = True
    streaming: bool = False
    favourite: bool = False
    last_played: Optional[float] = None  # unix timestamp
    play_time_s: float = 0.0
    source: str = "custom"  # steam | heroic | custom | streaming
    app_id: Optional[str] = None  # Steam AppID etc.
    version: Optional[str] = None
    description: str = ""
    tags: list[str] = field(default_factory=list)

    def to_dict(self) -> dict:
        return asdict(self)

    @classmethod
    def from_dict(cls, d: dict) -> "GameEntry":
        # Pop unknown keys to stay forward-compatible
        known = {f.name for f in cls.__dataclass_fields__.values()}
        return cls(**{k: v for k, v in d.items() if k in known})


# ── Library ───────────────────────────────────────────────────────────────────


class GameLibrary:
    """
    Manages the full list of GameEntry objects.
    Call scan() to populate; call save_cache() / load_cache() to persist.
    """

    def __init__(self):
        self.games: list[GameEntry] = []
        self._ids: set[str] = set()

    # ── Public API ────────────────────────────────────────────────────────────

    def scan(self):
        """Full rescan.  Loads cache first, then merges live data."""
        start = time.monotonic()
        self._try_load_cache()

        new_games: list[GameEntry] = []
        new_games.extend(self._scan_steam())
        new_games.extend(self._scan_heroic())
        new_games.extend(self._scan_custom())

        # Merge: update existing entries (preserve play stats / favourites),
        # add new ones, mark removed ones as not-installed.
        existing = {g.id: g for g in self.games}

        for ng in new_games:
            if ng.id in existing:
                eg = existing[ng.id]
                # Preserve user data
                ng.favourite = eg.favourite
                ng.last_played = eg.last_played
                ng.play_time_s = eg.play_time_s
                existing[ng.id] = ng
            else:
                existing[ng.id] = ng

        self.games = sorted(existing.values(), key=lambda g: g.name.lower())
        self._ids = set(existing.keys())

        self.save_cache()
        elapsed = time.monotonic() - start
        log.info("Library scan complete: %d games in %.2f s", len(self.games), elapsed)

    def add_game(self, entry: GameEntry):
        """Add or replace a custom game entry."""
        self.games = [g for g in self.games if g.id != entry.id]
        self.games.append(entry)
        self.games.sort(key=lambda g: g.name.lower())
        self._ids.add(entry.id)
        self.save_cache()

    def remove_game(self, game_id: str):
        self.games = [g for g in self.games if g.id != game_id]
        self._ids.discard(game_id)
        self.save_cache()

    def update_played(self, game_id: str, session_seconds: float):
        for g in self.games:
            if g.id == game_id:
                g.last_played = time.time()
                g.play_time_s += session_seconds
                break
        self.save_cache()

    # ── Cache ─────────────────────────────────────────────────────────────────

    def save_cache(self):
        os.makedirs(os.path.dirname(CACHE_PATH), exist_ok=True)
        try:
            with open(CACHE_PATH, "w") as f:
                json.dump([g.to_dict() for g in self.games], f, indent=2)
        except Exception as e:
            log.warning("Failed to save library cache: %s", e)

    def _try_load_cache(self):
        if not os.path.isfile(CACHE_PATH):
            return
        try:
            with open(CACHE_PATH) as f:
                data = json.load(f)
            self.games = [GameEntry.from_dict(d) for d in data]
            self._ids = {g.id for g in self.games}
            log.debug("Loaded %d games from cache", len(self.games))
        except Exception as e:
            log.warning("Failed to load library cache: %s", e)
            self.games = []
            self._ids = set()

    # ── Steam scanner ─────────────────────────────────────────────────────────

    def _scan_steam(self) -> list[GameEntry]:
        entries: list[GameEntry] = []
        steam_root = self._find_steam_root()
        if not steam_root:
            log.debug("Steam not found")
            return entries

        library_folders = self._steam_library_folders(steam_root)
        for lib in library_folders:
            apps_path = os.path.join(lib, "steamapps")
            if not os.path.isdir(apps_path):
                continue
            for fname in os.listdir(apps_path):
                if not fname.startswith("appmanifest_") or not fname.endswith(".acf"):
                    continue
                acf_path = os.path.join(apps_path, fname)
                entry = self._parse_acf(acf_path, apps_path)
                if entry:
                    entries.append(entry)

        log.info("Steam: found %d games", len(entries))
        return entries

    def _find_steam_root(self) -> Optional[str]:
        for path in STEAM_ROOTS:
            if os.path.isdir(path):
                return path
        return None

    def _steam_library_folders(self, steam_root: str) -> list[str]:
        """Parse libraryfolders.vdf to find all Steam library paths."""
        folders = [steam_root]
        vdf_path = os.path.join(steam_root, "steamapps", "libraryfolders.vdf")
        if not os.path.isfile(vdf_path):
            return folders
        try:
            with open(vdf_path, encoding="utf-8", errors="replace") as f:
                content = f.read()
            # Match "path" keys in vdf format
            for match in re.finditer(r'"path"\s+"([^"]+)"', content):
                p = match.group(1)
                if os.path.isdir(p) and p not in folders:
                    folders.append(p)
        except Exception as e:
            log.warning("libraryfolders.vdf parse error: %s", e)
        return folders

    def _parse_acf(self, acf_path: str, apps_path: str) -> Optional[GameEntry]:
        """Parse a Steam appmanifest_*.acf file into a GameEntry."""
        try:
            with open(acf_path, encoding="utf-8", errors="replace") as f:
                content = f.read()
        except OSError:
            return None

        def _field(key: str) -> str:
            m = re.search(r'"' + re.escape(key) + r'"\s+"([^"]*)"', content)
            return m.group(1) if m else ""

        app_id = _field("appid")
        name = _field("name")
        install_dir = _field("installdir")

        if not app_id or not name:
            return None

        # Check if actually installed (StateFlags & 4 == installed)
        state_str = _field("StateFlags")
        try:
            state_flags = int(state_str)
            installed = bool(state_flags & 4)
        except ValueError:
            installed = True

        install_path = os.path.join(apps_path, "common", install_dir)

        # Cover art (grid cache)
        cover = self._steam_cover(app_id)

        # Determine compat: check for Proton config
        compat = self._steam_compat(app_id)

        return GameEntry(
            id=f"steam_{app_id}",
            name=name,
            launch_cmd=["steam", f"steam://rungameid/{app_id}"],
            compat=compat,
            cover_path=cover,
            installed=installed,
            source="steam",
            app_id=app_id,
            description=f"Steam App ID: {app_id}",
        )

    def _steam_cover(self, app_id: str) -> Optional[str]:
        """Return local Steam grid cover path if it exists."""
        candidates = [
            os.path.expanduser(f"~/.local/share/Steam/userdata"),
        ]
        # Try the standard grid location
        grid_bases = [
            os.path.expanduser(f"~/.steam/steam/appcache/librarycache"),
            os.path.expanduser(f"~/.local/share/Steam/appcache/librarycache"),
        ]
        for base in grid_bases:
            for ext in (
                "_library_600x900.jpg",
                "_library_hero.jpg",
                "_header.jpg",
                ".jpg",
                ".png",
            ):
                p = os.path.join(base, f"{app_id}{ext}")
                if os.path.isfile(p):
                    return p
        return None

    def _steam_compat(self, app_id: str) -> str:
        """Guess compat layer from Steam compat config."""
        compat_cfg = os.path.expanduser(f"~/.steam/steam/config/config.vdf")
        if not os.path.isfile(compat_cfg):
            return "native"
        try:
            with open(compat_cfg, encoding="utf-8", errors="replace") as f:
                content = f.read()
            # If appid appears under CompatToolMapping it uses Proton
            if app_id in content and "proton" in content.lower():
                return "proton"
        except Exception:
            pass
        return "native"

    # ── Heroic scanner ────────────────────────────────────────────────────────

    def _scan_heroic(self) -> list[GameEntry]:
        entries: list[GameEntry] = []
        entries.extend(self._scan_heroic_epic())
        entries.extend(self._scan_heroic_gog())
        log.info("Heroic: found %d games total", len(entries))
        return entries

    def _scan_heroic_epic(self) -> list[GameEntry]:
        """Parse Heroic's Legendary (Epic) installed.json."""
        path = os.path.expanduser("~/.config/heroic/store/legendary/installed.json")
        if not os.path.isfile(path):
            return []
        try:
            with open(path) as f:
                data = json.load(f)
        except Exception as e:
            log.warning("Heroic Epic parse error: %s", e)
            return []

        entries: list[GameEntry] = []
        for app_name, info in data.items():
            title = info.get("title") or info.get("app_name") or app_name
            exe = info.get("executable", "")
            folder = info.get("install_path", "")
            if exe and folder:
                launch = [os.path.join(folder, exe)]
            else:
                # Fall back to heroic CLI
                launch = ["heroic", "--no-gui", "launch", app_name]

            cover = self._heroic_cover(app_name)
            entries.append(
                GameEntry(
                    id=f"epic_{app_name}",
                    name=title,
                    launch_cmd=launch,
                    compat="proton",  # Heroic defaults to Proton on Linux
                    cover_path=cover,
                    source="heroic",
                    app_id=app_name,
                )
            )
        return entries

    def _scan_heroic_gog(self) -> list[GameEntry]:
        """Parse Heroic GOG installed games from GamesConfig/*.json."""
        if not os.path.isdir(GOG_INSTALLED):
            return []
        entries: list[GameEntry] = []
        for fname in os.listdir(GOG_INSTALLED):
            if not fname.endswith(".json"):
                continue
            fpath = os.path.join(GOG_INSTALLED, fname)
            try:
                with open(fpath) as f:
                    cfg = json.load(f)
            except Exception:
                continue

            # Heroic GamesConfig structure
            for game_id, info in cfg.items():
                if not isinstance(info, dict):
                    continue
                title = info.get("title", game_id)
                exe = info.get("executable", "")
                folder = info.get("install_path", "")
                launch = (
                    [os.path.join(folder, exe)]
                    if exe and folder
                    else ["heroic", "--no-gui", "launch", game_id]
                )
                cover = self._heroic_cover(game_id)
                entries.append(
                    GameEntry(
                        id=f"gog_{game_id}",
                        name=title,
                        launch_cmd=launch,
                        compat="wine",
                        cover_path=cover,
                        source="heroic",
                        app_id=game_id,
                    )
                )
        return entries

    def _heroic_cover(self, app_name: str) -> Optional[str]:
        """Look for a cached cover image in Heroic's cache dirs."""
        cache_dirs = [
            os.path.expanduser(f"~/.config/heroic/images-cache"),
            os.path.expanduser(f"~/.cache/heroic/images"),
        ]
        for base in cache_dirs:
            if not os.path.isdir(base):
                continue
            for fname in os.listdir(base):
                stem = os.path.splitext(fname)[0]
                if app_name.lower() in stem.lower():
                    return os.path.join(base, fname)
        return None

    # ── Custom game scanner ───────────────────────────────────────────────────

    def _scan_custom(self) -> list[GameEntry]:
        """
        Load user-defined game entries from ~/.opengameos/games/*.json
        Each JSON file should match the GameEntry schema.

        Example file:
        {
          "id": "my_game",
          "name": "My Favourite Game",
          "launch_cmd": ["/usr/bin/mygame", "--fullscreen"],
          "compat": "native",
          "cover_path": "/home/user/pictures/mygame_cover.jpg"
        }
        """
        if not os.path.isdir(CUSTOM_GAMES_DIR):
            os.makedirs(CUSTOM_GAMES_DIR, exist_ok=True)
            self._write_example_custom_game()
            return []

        entries: list[GameEntry] = []
        for fname in sorted(os.listdir(CUSTOM_GAMES_DIR)):
            if not fname.endswith(".json"):
                continue
            fpath = os.path.join(CUSTOM_GAMES_DIR, fname)
            try:
                with open(fpath) as f:
                    data = json.load(f)
                if isinstance(data, list):
                    for d in data:
                        e = self._parse_custom_entry(d, fpath)
                        if e:
                            entries.append(e)
                elif isinstance(data, dict):
                    e = self._parse_custom_entry(data, fpath)
                    if e:
                        entries.append(e)
            except Exception as exc:
                log.warning("Custom game file '%s' error: %s", fpath, exc)

        log.info("Custom: found %d games", len(entries))
        return entries

    def _parse_custom_entry(self, data: dict, source_file: str) -> Optional[GameEntry]:
        if "name" not in data:
            log.warning("Custom entry missing 'name' in %s", source_file)
            return None
        if "launch_cmd" not in data:
            log.warning("Custom entry missing 'launch_cmd' in %s", source_file)
            return None

        game_id = data.get("id") or re.sub(r"\W+", "_", data["name"].lower())
        return GameEntry(
            id=f"custom_{game_id}",
            name=data["name"],
            launch_cmd=data["launch_cmd"]
            if isinstance(data["launch_cmd"], list)
            else [data["launch_cmd"]],
            compat=data.get("compat", "native"),
            cover_path=data.get("cover_path"),
            installed=data.get("installed", True),
            streaming=data.get("streaming", False),
            favourite=data.get("favourite", False),
            source="custom",
            description=data.get("description", ""),
            tags=data.get("tags", []),
        )

    def _write_example_custom_game(self):
        """Write an example custom game JSON so users know the format."""
        example = {
            "id": "example_game",
            "name": "Example Game",
            "launch_cmd": ["/usr/bin/example-game", "--fullscreen"],
            "compat": "native",
            "cover_path": "",
            "description": "Replace this with your own game.",
            "tags": ["example"],
        }
        os.makedirs(CUSTOM_GAMES_DIR, exist_ok=True)
        path = os.path.join(CUSTOM_GAMES_DIR, "example.json")
        with open(path, "w") as f:
            json.dump(example, f, indent=2)
        log.info("Wrote example custom game to %s", path)
