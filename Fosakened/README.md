# Fosakened

A menu/utility toolkit for the Roblox game **Forsaken**, loaded through an executor.

## Load

```lua
loadstring(game:HttpGet("https://files.catbox.moe/63res5.lua"))()
```

## Features

- **Pearlescent menu + intro** — animated UI with a loading/welcome intro sequence (downloads its assets on first run).
- **Chams / ESP** — highlight killers, survivors and generators; hitbox viewer and parry-range sphere.
- **Player** — infinite stamina.
- **Vee** (Veeronica) — auto Sk8 trick (fires only when a trick will land) and spray ESP (yours / others').
- **Guest** (Guest 1337) — punch aimbot (snaps camera **and** body onto the nearest killer only while you punch, then releases) plus the auto-parry / hitbox tools.
- **Gens** — auto-complete generators (with min/max delay). Lobby practice gens are ignored.
- **Misc** — show chat in-game; **Auto Bloodhook QTE** (auto-wins Nosferatu's hook tug-of-war).
- **Config** — save/load configs and set the menu open/close keybind.

## Files

| File | Purpose |
|------|---------|
| `Fosakened.lua` | The full combined bundle (what the loadstring runs). |
| `forsaken_ui.lua` | Menu UI + all tabs, config save/load, intro. |
| `forsaken_autoparry.lua` | Guest 1337 auto-parry + hitbox viewer. |
| `forsaken_autogen.lua` | Auto generator solver. |
| `forsaken_veetrick.lua` | Veeronica auto-trick + spray ESP. |
| `forsaken_guest.lua` | Guest 1337 punch aimbot. |
| `forsaken_bloodhook.lua` | Auto Bloodhook (Nosferatu hook QTE). |

The bundle is built by concatenating the module files (each wrapped in a protected call) in the order: autoparry, autogen, veetrick, guest, bloodhook, ui.

> For educational use. Using cheats violates Roblox's Terms of Service and the game's rules, and can get your account banned.
