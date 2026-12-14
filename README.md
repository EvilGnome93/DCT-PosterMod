# DCT-PosterMod: Poster for DataCenter Tycoon

A **Poster** you can build on walls. Copy an image link, look at the poster, press **V**, and the image appears. Change
its size and shape whenever you like. It works in co-op: everybody sees the same image.

> **Experimental.** Tested in single player. Co-op is built for and should work, but has not been tested with a second
> player yet. Back up your saves before trying it, and please report problems in
> [Issues](https://github.com/EvilGnome93/DCT-PosterMod/issues).

*Nederlands: zie [onderaan](#nederlands).*

## Requirements

- DataCenter Tycoon (Steam, Windows)
- [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) 4.0.0
- [DCT ModKit](https://github.com/MajinBarx/DCTModKit) 0.2.1 or newer
- Windows 10 or 11 (the mod uses the built-in PowerShell and `curl.exe` to download images)
- **Co-op: every player needs this mod**, in the same version

## Installing

Download `DCT-PosterMod-<version>.zip` from [Releases](https://github.com/EvilGnome93/DCT-PosterMod/releases) and
unpack it so you get `DataCenter Tycoon\DCTMods\PosterMod\mod.json`. Start the game and load a save; the
**Poster** is at the end of the build menu.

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
- The link is never put into a command line. Downloads run in a separate, hidden PowerShell process, so the game never
  waits for the internet.
- Clipboard text that is not a valid link is refused and never written to a log.

## Settings

The [DCT Launcher](https://github.com/MajinBarx/DCT-Launcher) shows a settings window for this mod (in English or
Dutch). Without the launcher, edit `config.json` in the mod folder. Values outside the allowed range are corrected by
the mod.

| Setting | Default | Range |
|---|---|---|
| `language` | `auto` (like the game) | `auto`, `en`, `nl` |
| `key` (paste link) | `V` | a letter or digit, not `E` |
| `shape_key` | `F` | a letter or digit, not `E` |
| `image_fit` | `fill` (fill the poster, edges may be cut off) | `fill`, `fit` (whole image, white bars) |
| `max_download_mb` | 8 | 1 to 32 |
| `max_image_px` | 4096 | 256 to 8192 |
| `max_texture_px` (sharpness) | 1024 | 256 to 2048 |
| `timeout_s` | 15 | 3 to 60 |
| `max_redirects` | 3 | 0 to 5 |
| `max_url_length` | 512 | 32 to 2048 |
| `cache_mb` | 200 | 10 to 2000 |

Restart the game after changing a setting.

## Problems?

- The game's log: `DataCenter Tycoon\AITycoon\Binaries\Win64\ue4ss\UE4SS.log`, lines with `[PosterMod]`.
- The download helper's log: `DCTMods\PosterMod\cache\worker.log` (why an image failed).
- Downloaded images are kept in `cache\img`. With the game closed you can delete the whole `cache` folder; the mod
  makes a new one.

## Removing

Delete the `PosterMod` folder. Posters stay in your saves as wall signs.

## License

[MIT](LICENSE). This mod only uses the game's own models and the DCT ModKit API; it adds no game assets and changes no
game code.

---

## Nederlands

Een **Poster** die je op muren bouwt. Kopieer een afbeeldingslink, kijk naar de poster, druk op **V** en de afbeelding
verschijnt. Formaat en vorm pas je aan wanneer je wilt. Werkt in co-op: iedereen ziet dezelfde afbeelding.

> **Experimenteel.** Getest in singleplayer; co-op is nog niet met een tweede speler getest. Maak eerst een back-up van
> je saves.

**Nodig:** UE4SS 4.0.0, DCT ModKit 0.2.1 of nieuwer, Windows 10/11. **In co-op heeft elke speler deze mod nodig**
(dezelfde versie).

**Installeren:** download de ZIP bij [Releases](https://github.com/EvilGnome93/DCT-PosterMod/releases) en pak hem uit
zodat je `DataCenter Tycoon\DCTMods\PosterMod\mod.json` krijgt. Maak eerst een
back-up van je saves (`%LOCALAPPDATA%\AITycoon\Saved\SaveGames`).

**Gebruik:**

- Bouwmenu → **Poster**: plaats hem op een muur, net als een wandbord.
- Kopieer een afbeeldingslink, kijk naar de poster en druk op **V**.
- **E** op een poster: formaat wijzigen met het **muiswiel** of **pijl omhoog/omlaag** (40 tot 250 %). **E** of
  **linksklik** bewaart, **rechtsklik** annuleert.
- **F** op een poster: volgende vorm (liggend, staand, vierkant).

**Links:** PNG, JPEG, GIF en BMP (geen WebP). Gebruik een link die online blijft: Discord-bijlagen verlopen na ongeveer
een dag.

**Co-op:** iedereen mag elke poster aanpassen. Link, formaat en vorm staan op de poster zelf, het spel stuurt ze naar
alle spelers. Elke pc downloadt de afbeelding zelf met dezelfde veiligheidscontroles. Je moet binnen ongeveer 5 m van de
poster staan om hem te wijzigen.

**Veiligheid:** alleen http/https, geen lokale of privé-adressen, maximaal 8 MB, 4096 × 4096 pixels en 15 seconden, en
alleen echte afbeeldingen. De link komt nooit in een opdrachtregel terecht.

**Instellingen:** via de DCT Launcher (Nederlands of Engels) of in `config.json`; zie de tabel hierboven. Herstart het
spel na een wijziging.

**Verwijderen:** verwijder de map `PosterMod`. Posters blijven als wandborden in je saves staan.
