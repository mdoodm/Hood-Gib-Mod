<p align="center">
  <img src="assets/banner.svg" alt="Hood | Gib Mod: a row of five hotbar slots, each with a held item and the animation it triggers. An empty hand stomps, a pistol shoots the victim by the collar, a rifle puts a foot on the chest (selected, outlined in red), a knife stabs and a bat swings. A hold-for-animation prompt sits above, and three log lines show a knockdown roll, the foot pin and the head coming off on the frame of the shot" width="100%">
</p>

Shoot someone and it shows: blood where the hit landed, heads and limbs that come off, and short hold-to-play animations on anyone you knock down. Early beta, so expect rough edges.

<a href="https://github.com/mdoodm/Hood-Gib-Mod/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/mdoodm/Hood-Gib-Mod?include_prereleases&label=release&color=c4303c&labelColor=1a1e28"></a>
<img alt="For HOOD 0.14.30" src="https://img.shields.io/badge/HOOD-0.14.30-e9e6df?labelColor=1a1e28">
<img alt="Beta" src="https://img.shields.io/badge/status-beta-e9e6df?labelColor=1a1e28">
<img alt="Visual and local, no new network messages" src="https://img.shields.io/badge/network-no%20new%20messages-e9e6df?labelColor=1a1e28">

**[Download the latest release](https://github.com/mdoodm/Hood-Gib-Mod/releases/latest)** or read [how to install](#install)

---

## What you get

- **Blood where it happened.** It sprays from the wound, in the direction of the hit, and pools on the floor.
- **Heads and limbs come off.** Two to three headshots with a pistol take a head off. One close shotgun blast can take limbs or a head.
- **People react.** Citizens scream when they see it, using the game's own scream sounds. Lose an arm and you stop fighting. Lose a leg and you go down.
- **Knockdowns.** A lost leg, heavy damage, or very low health can put an NPC on the ground. A gun hit that would knock down does so about 1 time in 8. Under 10% health there is a 25% chance, otherwise they keep fighting. Downed NPCs squirm and stay down for about 30 seconds.
- **Animations.** Hold the prompt on a downed NPC to play a short animation. What you hold decides which one. You can't be hurt while it plays, and your weapon shows in your hands.

## Animations

| You hold | What happens |
|---|---|
| Nothing, or another item | You stomp |
| Pistol | You pick the victim up by the collar and shoot |
| Rifle | Foot on the chest, then the shot. Sometimes a rifle-butt strike instead |
| Knife | A kneeling stab |
| Bat | A swing |

The friendly Kastel family crew never get the prompt.

## Install

You need **HOOD 0.14.30**. Older versions may work but are not supported.


1. **Copy the files in `mods/`** into HOOD's user data folder, in a `mods` folder (create it if it isn't there):
   - Windows: `%APPDATA%\Godot\app_userdata\HOOD\mods\`
   - Linux (Steam and Proton): `~/.local/share/Steam/steamapps/compatdata/<HOOD app id>/pfx/drive_c/users/steamuser/AppData/Roaming/Godot/app_userdata/HOOD/mods/`
2. **Copy `override.cfg`** into HOOD's game folder, next to `HOOD.exe`. If you already have an `override.cfg` for another mod, add its `Gore=` and `Exec=` lines under `[autoload]` in yours instead.
3. Start HOOD. A game update can remove `override.cfg`. If that happens, copy it back.

Back up your saves before you try any mod. To uninstall, delete `override.cfg` (or the two lines you added) and the files in `mods/`.

## Settings

Open `hood_exec.gd` and `hood_gore.gd` in a text editor. Every setting is a `var NAME := value` line near the top, with a comment.

| Setting | Default | What it does |
|---|---|---|
| `ENABLED` | true | Master switch. It is in both files. |
| `EXEC_KNOCKDOWN_GUN_CHANCE` | 0.125 | Chance a heavy gun hit knocks an NPC down (1 in 8). |
| `EXEC_RIFLE_BUTT_CHANCE` | 0.35 | Chance a rifle animation is the butt strike. |
| `EXEC_STRIKE_TABLE` | true | The knife, rifle-butt and bat animations. Off means the stomp and the foot pin instead. |
| `EXEC_GODMODE` | true | You can't be hurt while an animation plays. |
| `EXEC_CAM_INTERP`, `EXEC_ROOT_SMOOTH` | true | Smoother camera and movement during an animation. Turn them off if it looks odd. |
| `PISTOL_HEADSHOTS_NEEDED` | 2 | Headshots to take a head off with the pistol. It is in `hood_gore.gd`. |

## Multiplayer

The mod changes visuals and local behaviour and sends no new network messages. In co-op the host's game decides who gets hurt. Players without the mod see a knockdown and then a sudden death, without the animation. It has only been tested solo.

## Known issues

- The animations are new and have had little testing. Arms, wrists or legs may look off in places.
- A knife or rifle-butt strike in a very tight spot can clip into a wall.
- An explosion can still knock you down while an animation plays.
- Not tested on slopes or with a second player.
- The shotgun reuses the pistol animation.

## Report a problem

Say which weapon you held, what happened and roughly where. A screenshot or a short clip helps a lot. To get a log, set `DEBUG := true` in `hood_exec.gd`. The mod then writes `exec_log.txt` in the `mods` folder, and you can attach it.

## Credits

- Inspired by the animations in *Hatred* (2025) by Destructive Creations. This mod has no code, models, animation data or other files from that game. The animations here were authored for HOOD's own character rig.
- Not affiliated with the HOOD developers or with Destructive Creations. No game files are included.
- Assisted with AI tools: code, animation tables and testing.
- Use at your own risk. Provided as is.
