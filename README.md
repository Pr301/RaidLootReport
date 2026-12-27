# RaidLootReport

A World of Warcraft addon for **WoW Forever**. It records who received which item in a raid, lists it in game, and gives you the raw data to paste into a spreadsheet.

## Install

Copy this folder into `World of Warcraft/_forever_/Interface/AddOns/RaidLootReport`. The folder must be named `RaidLootReport`.

## Usage

Loot is recorded automatically while you're in a raid instance, or in a dungeon with a raid group. The report opens when you leave the raid. Every raid is kept separately, including after a logout, until you delete it.

Items are listed under the last boss killed, with item names in their quality color and player names in their class color. Hover over an item for its tooltip, or Shift-click it to link it in chat.

To add a note to an item, click **Add note** and type. Notes save as you type, and Enter or Escape leaves the box. They're the last column of the raw data. Deleting a raid deletes its notes too.

The window opens on your latest raid. The calendar icon in the top right shows every recorded raid on the day it started; click one to see its loot. **Raw data** and **Delete raid** apply to the raid you're looking at.

Coming back to the same raid within 6 hours continues it. After that, or when a boss you already killed there dies again, a new raid starts.

For a spreadsheet, press **Raw data**. The text is already selected, so press Cmd+C (Mac) or Ctrl+C (Windows) and paste into cell A1. **Format** switches between tabs, which paste straight into columns in Google Sheets, Excel and Numbers, and CSV.

| Command | What it does |
| --- | --- |
| `/rlr` | Open or close the report |
| `/rlr uncommon`, `rare`, `epic` | Set the minimum quality (default: rare) |
| `/rlr reset` | Delete all recorded raids, after a confirmation |
| `/rlr auto` | Turn opening the report when you leave a raid on or off |
| `/rlr test` | Add 4 dummy raids on 22, 23 (two) and 24 December |
| `/rlr cleartest` | Remove the dummy raids, and nothing else |

The minimum quality only filters the report. Everything Uncommon or better is recorded, so you can change it afterwards.

## Limits

- Only items a player received are listed, not loot left on a corpse. Later trades aren't tracked.
- "Last boss" is the most recent boss killed, so trash loot after a boss shows that boss.
- Loot the game doesn't announce to you (for example, if you're out of range or offline) can't be recorded.
- Not tested in game yet.

## License

[MIT](LICENSE)
