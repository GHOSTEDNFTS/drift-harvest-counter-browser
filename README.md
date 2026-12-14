# Drift Harvest Counter

This Windows overlay shows harvestable nodes observed by the Otherside client and points toward resource sectors on the current deed.

1. Download [Drift-Harvest-Counter-Windows.zip](https://github.com/drdogeDOTeth/drift-harvest-counter/releases/latest/download/Drift-Harvest-Counter-Windows.zip). Extract the ZIP to a normal folder and keep its files together.
2. Double-click **Start Harvest Counter.cmd**. Look for **Drift Harvest Counter** in the notification area, including under hidden icons.
3. Focus Otherside and land on a deed. The overlay sits directly above the game's deed card at the lower right. It hides in Orbit and on loading screens, then refreshes when you land again. Automatic arrows appear as the client reports harvestable nodes for a recognized resource. If the game omits a sector, the overlay can look it up after the game log reports the current deed ID.

The overlay tracks each resource separately. Its arrow disappears on the next update after the log marks that resource’s last observed node unavailable. If the game initializes more nodes later, the arrow can return. HUD recognition has been checked at 1920 × 1080 in Windowed Fullscreen.

## Teach the overlay a new resource

If automatic guidance leaves a resource unresolved, read its direction on the game’s deed card. Right-click the tray icon and choose **Set resource sector**, the resource name, and its direction. This shows the chosen arrow and teaches the icon when the card is readable. Choose **Show all harvestable HUD sectors** to return to automatic guidance. Learned icons are saved locally for later runs.

If the heading is hard to read, the overlay shows the resource’s cardinal direction as text. A visible resource ring can take priority over the arrows and receive yellow brackets. Turn off **Highlight visible resource markers** in the tray to keep using sector guidance.

## Local data

The overlay reads the game log under `%LOCALAPPDATA%\M2Development\Saved\Logs` and samples the visible game HUD. The count covers nodes your client has observed. Sector arrows indicate a general direction.

When the HUD leaves a harvestable resource without a direction, the fallback requests the public plot ID from the [Otherside deed metadata service](https://api.otherside.xyz/lands/37802). The request includes only the public deed number. Turn off **Find missing sectors from deed metadata** in the tray for the current session, or run the script with `-HudOnly` to start with the lookup disabled.

## Chest Tracker

Right-click the tray icon and choose **Open Chest Tracker** to compare [OSWiki’s community crate reports](https://oswiki.xyz/otherside/map) with your visit and opened history. **OSWiki deeds to check** shows active reports with neither a logged landing nor a saved opened mark. **All OSWiki reports** includes visited deeds and closed reports. **All tracked deeds** also shows visits without an OSWiki report.

Keep the tray app running to record landings automatically. A visit appears when the game log identifies the deed. Repeat visits increase its count. Paste your opened deed IDs into **Opened deed IDs** and choose **Mark opened**. With the box empty, the same button marks selected rows. Use **Undo opened** to correct an entry.

On the surface, **Chest detected** means the game logged a reward chest for this landing. A report from OSWiki can show after the log provides the current deed ID. The game log can detect chests you already opened, so your saved history adds the **Opened by you** label. Use **Mark chest on this deed opened** in the tray or mark it in the tracker. The tracker records history by deed ID.

The tracker retrieves the public crate feed at startup and every 15 minutes and keeps the last successful list for offline use. Your visits, opened list, and game sightings are stored on this PC under `%LOCALAPPDATA%\DriftHarvestCounter\chest-tracker.json`. The tracker sends no player data to OSWiki.

## Drift Watchlist

Open **index.html** from the Windows ZIP in your browser to save Orbit harvest-condition sightings by deed. Filter reports by condition and age, or export and import them to share with your group.

![Drift Watchlist showing the sighting form and reported deeds](drift-watchlist-preview.png)

The preview uses sample reports.
