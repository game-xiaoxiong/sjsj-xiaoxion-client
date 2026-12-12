# Bundled Flash PPAPI runtime

- Distribution: Clean Flash 34.0.0.376 (community-modified build).
- Release: https://github.com/darktohka/clean-flash-builds/releases/tag/v1.54
- Archive: ChineseFlash-Patched-Win-34.0.0.376.7z
- Archive SHA256: `19a8d1036110af024dc877ca96a9184835c3e944fb14ca8d509662f00bf1bd31`
- Original archive DLL: `flash32/pepflashplayer32_34_0_0_376.dll`
- Bundled DLL: `pepflashplayer.dll` (32-bit release PPAPI).
- `manifest.json` is from the same archive's `flash32` directory.

Only the PPAPI runtime and its manifest are integrated. No Flash Center,
installer, updater, ActiveX component, or FlashPatch executable is bundled.

The application prefers this tested runtime over system-installed plugins.
`MAIYATANG_FLASH_PATH` remains available as an explicit override.

Verification: Electron 11.5.0 ia32 / Chromium 87 loaded the game's Flash login
screen without the upgrade overlay on 2026-10-16. This was a login-screen smoke
test, not a complete authenticated gameplay test.
