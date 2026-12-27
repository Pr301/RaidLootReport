# RaidLootReport

A World of Warcraft addon for **WoW Forever**. It records who received which item in a raid, lists it in game, and gives you the raw data to paste into a spreadsheet.

## Install

Copy this folder into `World of Warcraft/_forever_/Interface/AddOns/RaidLootReport`. The folder must be named `RaidLootReport`.

## Usage

Loot is recorded automatically while you're in a raid instance, or in a dungeon with a raid group. The report opens when you leave the raid. It stays available, including after a logout, until you reset it.

Items are listed under the last boss killed, with item names in their quality color and player names in their class color. Hover over an item for its tooltip, or Shift-click it to link it in chat.

To add a note to an item, click **Add note** and type. Notes save as you type, and Enter or Escape leaves the box. They're the last column of the raw data. `/rlr reset` clears them along with the loot.

For a spreadsheet, press **Raw data**. The text is already selected, so press Cmd+C (Mac) or Ctrl+C (Windows) and paste into cell A1. **Format** switches between tabs, which paste straight into columns in Google Sheets, Excel and Numbers, and CSV.

| Command | What it does |
| --- | --- |
| `/rlr` | Open or close the report |
| `/rlr uncommon`, `rare`, `epic` | Set the minimum quality (default: rare) |
| `/rlr reset` | Clear all recorded loot, after a confirmation |
| `/rlr auto` | Turn opening the report when you leave a raid on or off |

The minimum quality only filters the report. Everything Uncommon or better is recorded, so you can change it afterwards.

## Limits

- Only items a player received are listed, not loot left on a corpse. Later trades aren't tracked.
- "Last boss" is the most recent boss killed, so trash loot after a boss shows that boss.
- Loot the game doesn't announce to you (for example, if you're out of range or offline) can't be recorded.
- Not tested in game yet.

## License

[MIT](LICENSE)
