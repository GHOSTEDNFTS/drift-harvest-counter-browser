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

The separate **index.html** file is an optional local Drift Watchlist. Open it in your regular browser. Any reports you choose to share can be exported and imported there.
