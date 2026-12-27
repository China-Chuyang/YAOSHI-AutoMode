# Changelog

## Unreleased

- Added a tray selection dialog to enable or disable applications discovered by the local game-library scan without editing `games.json` manually.
- Added a tray pause/resume control. Pausing restores any saved pre-game performance mode before suspending automatic switching.


## 1.2.1 - public-source credential boundary

- Removed device-specific MQTT identity extraction from public source.
- Added a documented local-only MQTT identity provider interface.
- Added `private/` and common credential/capture exclusions to `.gitignore`.
- Clarified compatibility limits and local broker exposure risks.

## 1.2.0 - source consolidation

- Consolidated the validated mode switcher, game monitor, local game scanner, and native tray host into a standalone source tree.
- Added automatic game-library scanning and a manual tray scan action.
- Added live `games.json` reload, installer/uninstaller, and Windows validation workflow.
