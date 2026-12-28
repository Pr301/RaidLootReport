# RaidLootReport

A World of Warcraft addon for **WoW Forever**. It records who received which item in a raid, lists it in game, and gives you the raw data to paste into a spreadsheet.

## Install

Copy this folder into `World of Warcraft/_forever_/Interface/AddOns/RaidLootReport`. The folder must be named `RaidLootReport`.

## Usage

Loot is recorded automatically while you're in a raid instance, or in a dungeon with a raid group. Click the minimap icon or type `/rlr` to open the report, or turn on opening it when you leave a raid in the options. Every raid is kept separately, including after a logout, until you delete it.

Items are listed under the last boss killed, with item names in their quality color and player names in their class color. Hover over an item for its tooltip, or Shift-click it to link it in chat.

To add a note to an item, click **Add note** and type. Notes save as you type, and Enter or Escape leaves the box. Everyone has their own note per item, shown as `Name: note`; hover to read them all. They share one column of the raw data. Deleting a raid deletes its notes too.

The window opens on your latest raid. The calendar icon in the top right shows every recorded raid on the day it started; click one to see its loot. **Raw data** and **Delete raid** apply to the raid you're looking at.

Coming back to the same raid within 6 hours continues it. After that, or when a boss you already killed there dies again, a new raid starts.

**Options** has the guild sync settings, opening the report when you leave a raid (off by default), showing the minimap icon, and the list of raids to track. Unticked raids aren't recorded or received; raids you already have are kept.

For a spreadsheet, press **Raw data**. The text is already selected, so press Cmd+C (Mac) or Ctrl+C (Windows) and paste into cell A1. **Format** switches between tabs, which paste straight into columns in Google Sheets, Excel and Numbers, and CSV.

The last two columns are formulas: **Icon** shows the item's icon, loaded from Blizzard's image server, and **Link** opens the item on Wowhead. The icon needs Google Sheets, or an Excel version with the `IMAGE` function (Microsoft 365, Excel for the web or Excel 2024).

| Command | What it does |
| --- | --- |
| `/rlr` | Open or close the report |
| `/rlr options` | Open the options |
| `/rlr sync` | Check guild members for missing raids now |
| `/rlr uncommon`, `rare`, `epic` | Set the minimum quality (default: rare) |
| `/rlr reset` | Delete all recorded raids, after a confirmation |
| `/rlr auto` | Turn opening the report when you leave a raid on or off |
| `/rlr test` | Add 4 dummy raids on 22, 23 (two) and 24 December |
| `/rlr cleartest` | Remove the dummy raids, and nothing else |
| `/rlr help` | List the commands in chat |

The minimum quality only filters the report. Everything Uncommon or better is recorded, so you can change it afterwards.

## Guild sync

Raids where more than half of the group is in your guild are shared with guild members who have the addon, whether or not they were there. This happens by itself after you log in, leave a raid or write a note, with anyone online at that time. Copies of the same raid are merged, so loot that one person's game missed is filled in from the others.

- Only raids from the last 30 days are synced. Older ones you already have are kept. The option to sync all raids asks your guild members for older ones too, which can be slow or fail with a lot of data.
- The game blocks addon messages inside instances, so nothing is sent until you're out.
- Deleting a raid only deletes your own copy, and syncing doesn't bring it back.
- Any guild member could send false data with a modified addon, so treat reports as shared notes rather than proof.
- Raids recorded before version 1.1 aren't sent, because they don't say which guild they belong to.

## Limits

- Only items a player received are listed, not loot left on a corpse. Later trades aren't tracked.
- "Last boss" is the most recent boss killed, so trash loot after a boss shows that boss.
- Loot the game doesn't announce to you (for example, if you're out of range or offline) can't be recorded.
- Not tested in game yet.

## License

[MIT](LICENSE)
