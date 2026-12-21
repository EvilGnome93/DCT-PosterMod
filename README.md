# DCT-PosterMod: Poster for DataCenter Tycoon
<img width="2191" height="571" alt="image" src="https://github.com/user-attachments/assets/b46b7989-f41a-4b28-bd9d-0681ad54ad98" />


A **Poster** you can build on walls. Copy an image link, look at the poster, press **V**, and the image appears. Change
its size and shape whenever you like. It works in co-op: everybody sees the same image.

> Tested in co-op. Back up your saves before trying the mod, and please report problems in
> [Issues](https://github.com/EvilGnome93/DCT-PosterMod/issues).


## Requirements

- DataCenter Tycoon (Steam, Windows)
- [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) 4.0.0
- [DCT ModKit](https://github.com/MajinBarx/DCTModKit) 0.8.0 or newer
- Windows 10 or 11. The mod starts a PowerShell script (`scripts\worker.ps1`) in the background. It downloads the images
  with Windows' own `curl.exe` and reads the link from your clipboard when you press V
- **Co-op: every player needs this mod**, in the same version

## Installing

The easy way: install **Poster** with the [ModRack Launcher](https://github.com/ModworksDCT/DCT-Launcher) (before: DCT Launcher).
It also installs UE4SS and the DCT ModKit, and keeps the mod up to date.

By hand: download `DCT-PosterMod-<version>.zip` from [Releases](https://github.com/EvilGnome93/DCT-PosterMod/releases) and
unpack it so you get `DataCenter Tycoon\DCTMods\PosterMod\mod.json`. Start the game and load a save; the
**Poster** is at the end of the build menu. The main menu stands still for about 6 seconds once per game start: that is
when the mod starts its download helper.

Back up your saves first, as with any mod: `%LOCALAPPDATA%\AITycoon\Saved\SaveGames`.

## Using it

| | |
|---|---|
| Build menu → **Poster** | Place it on a wall like a wall sign. The build preview shows the poster's shape. |
| Copy an image link, look at the poster (from up to about 4.5 m), press **V** | The poster shows that image. |
| **E** on a poster | Resize mode: **mouse wheel** or **arrow up/down** changes the size (40 to 250 %). |
| **F** on a poster | Next shape: landscape, portrait, square. Works in and out of resize mode. |
| **E** again or **left click** | Saves the new size. |
| **Right click** | Cancels the resize. |

Resize mode also ends (and saves) when you walk away or do nothing for 20 seconds. Only the picture changes size; the
poster's hit box on the wall stays the same. Moving and selling work like for any other buildable.

**Links:** PNG, JPEG, GIF (first frame) and BMP. WebP is not supported. Use a link that stays online: Discord
attachment links, for example, expire after about a day, so other players (or you on another PC) would see
"Image failed" later.

## Co-op

- Everybody needs the mod. Anybody can change any poster.
- The link, size and shape are stored on the poster itself (as small marks on the wall sign it is built from). The game
  sends those to all players, so there is no extra network traffic and nothing extra to set up.
- Every player's PC downloads the image itself, with the same safety checks (below). Only the host's game saves.
- Changes only reach the game when you stand near the poster (within about 5 m), because the game ignores drawing on a
  wall sign from further away.

## Privacy

Every player's PC downloads a poster's image itself, straight from the website in the link. Like any website, that
site sees the IP address of everyone who downloads from it. So in co-op, whoever controls the website of a link on a
poster can see the IP addresses of all players in the game.

That is why a new image does not load by itself. The poster first shows the name of the website, for example
*"Image from i.imgur.com: look here and press V to load it"*, and nothing is downloaded until you do. Links you paste
yourself load right away, and images that are already in your cache still show. The cache is cleaned when it gets too
big, so an older image of your own can ask again after a restart.

If you only play alone or with people you trust, turn on **Load images from other players** (`load_others`) to load
everything by itself. Version 0.5.0 had this on by default; if you keep your old `config.json`, it stays on.

## Saves

Posters are saved as wall signs that carry a poster mark, so saves always load, with or without the mod. Without the
mod they are plain wall signs with a few small marks on them.

## Safety

A poster's link can come from another player, so the mod treats it as untrusted:

- Only `http` and `https` links, only normal URL characters, at most 512 characters, no user names in the address.
- No local or private addresses (localhost, `10.x`, `192.168.x`, `172.16-31.x`, link-local, IPv6 private and so on).
  The host name is resolved first and every address is checked; the download is pinned to the checked address. Every
  redirect is checked again.
- At most 8 MB, 4096 × 4096 pixels and 15 seconds per download. The file must really be an image; it is converted to a
  fresh PNG before the game loads it.
- The link is never put into a command line. Downloads run in a separate, hidden PowerShell process
  (`scripts\worker.ps1`, stops together with the game), so the game never
  waits for the internet.
- The clipboard is only read when you press V while looking at a poster. Text that is not a valid image link is
  refused by the download helper itself: it never reaches the game, a file or a log.

## Settings

The [ModRack Launcher](https://github.com/ModworksDCT/DCT-Launcher) shows a settings window for this mod (in English or
Dutch). Without the launcher, edit `config.json` in the mod folder. Values outside the allowed range are corrected by
the mod.

| Setting | Default | Range |
|---|---|---|
| `language` | `auto` (like the game) | `auto`, `en`, `nl` |
| `key` (paste link) | `V` | a letter or digit, not `E` |
| `shape_key` | `F` | a letter or digit, not `E` |
| `load_others` | `false` (wait until you press V, see [Privacy](#privacy)) | `true` (load images of other players by itself), `false` |
| `image_fit` | `fill` (fill the poster, edges may be cut off) | `fill`, `fit` (whole image, white bars) |
| `max_download_mb` | 8 | 1 to 32 |
| `max_image_px` | 4096 | 256 to 8192 |
| `max_texture_px` (sharpness) | 1024 | 256 to 2048 |
| `timeout_s` | 15 | 3 to 60 |
| `max_redirects` | 3 | 0 to 5 |
| `max_url_length` | 512 | 32 to 2048 |
| `cache_mb` | 200 | 10 to 2000 |

Restart the game after changing a setting.

## Other mods

- [Area Extension](https://github.com/ModworksDCT/DCT-AreaExtension): posters work on its rebuilt hall walls and in its
  office (not on the window walls).
- [The Office](https://github.com/p0st21/DCT-TheOffice) 0.2.1: posters work in its room, except on the wall with the door,
  seen from inside the office. The game keeps that spot taken (its own wall shelves can't go there either).
  The Office is supported in version 0.2.1 only. Version 0.2.4 brings a second floor of its own, which does not go
  together with Second Floor, so it is not supported.
- The game only takes its own hall walls as walls. Poster tells it about the walls of other mods (thin, upright blocks
  on the floor), so posters and the game's wall signs can hang there too.
- [Second Floor](https://github.com/TheBeepBoop/DCT-Second-Floor): not upstairs yet. The game hangs posters and wall signs
  at a fixed height above the ground floor, which upstairs is under your feet. A fix is offered to Second Floor's maker.

## Problems?

- The game's log: `DataCenter Tycoon\AITycoon\Binaries\Win64\ue4ss\UE4SS.log`, lines with `[PosterMod]`.
- The download helper's log: `DCTMods\PosterMod\cache\worker.log` (why an image failed).
- Downloaded images are kept in `cache\img`. With the game closed you can delete the whole `cache` folder; the mod
  makes a new one.

## Removing

Delete the `PosterMod` folder. Posters stay in your saves as wall signs.

## License

All rights reserved, see [LICENSE](LICENSE). You're free to play with this mod and show it in videos and streams. Want to
use its code, models or pictures, or upload it somewhere else? Just ask me first.
Versions up to and including 1.0.6 were released under the MIT License and stay under it.

This mod only uses the game's own models and the DCT ModKit API; it adds no game assets and changes no
game code.
