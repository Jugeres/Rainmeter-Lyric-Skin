# Rainmeter-Lyric-Skin

Minimalist YouTube lyrics widget for Rainmeter. Metadata comes from Chrome via
**WebNowPlaying**; lyrics are fetched and cached per song.

## Features

- 3-line display: previous / active / next lyric.
- Smooth line transition (~220 ms easing).
- Two display variants:
  - **Fill** — karaoke-style gradient fill on the active line.
  - **Normal** — plain active line, no fill.
- Long lyrics wrap instead of being cut with `...` (configurable 1–4 lines).
- Fallback chain: local Genius correction → LRCLIB synced → LRCLIB plain →
  `lyrics.ovh` → YouTube description scrape.
- Per-song disk cache (survives Rainmeter refresh) and per-song timing offset.
- Hover UI for colors, presets (Small / Medium / Big / Vertical), font sizes,
  width, scroll resize handle, and variant switch.
- Inter font is bundled under `@Resources/Fonts` (SIL Open Font License).

## Install

1. Install [Rainmeter](https://www.rainmeter.net/) (64-bit).
2. Install the Chrome extension **WebNowPlaying** and enable its Rainmeter
   adapter (port `8974`).
3. Install `WebNowPlaying.dll` v3.0.0-alpha.4 x64 into
   `%APPDATA%\Rainmeter\Plugins\`.
4. Copy the `MinimalLyrics` folder into
   `%USERPROFILE%\OneDrive\Documents\Rainmeter\Skins\` (or your Rainmeter
   `Skins` folder).
5. In Rainmeter Manage, refresh the skin and play a song in YouTube.

> The plugin DLL is intentionally not included in this repository.

> `@Resources/lyrics.lua` is saved as **UTF-16 LE with BOM**. Rainmeter 4.5
> needs this encoding to handle Unicode lyrics correctly; the skin reads the
> raw UTF-8 response from `api_response.txt` because `GetStringValue()` turns
> non-ASCII text into `?` in Lua. Do not re-save the script as UTF-8.

## Configuration

Right-click the skin for **Custom skin actions**, or hover over the widget:

- `Variant: Normal` / `Variant: Fill`
- `Batas baris lirik (1-4)...`
- colors, font sizes, width, offset, presets, position, reset, guide.

Everything is stored in `MinimalLyrics.ini` under `[Variables]`.
See `MinimalLyrics/PANDUAN.txt` for the full Indonesian guide.

## License

Skin code: MIT. Bundled Inter font: SIL Open Font License 1.1
(see `MinimalLyrics/@Resources/Fonts/OFL-LICENSE.txt`).
