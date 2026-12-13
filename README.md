# Drift Harvest Counter

This Windows overlay shows harvestable nodes observed by the Otherside client and points toward resource sectors on the current deed.

1. Download **Drift-Harvest-Counter-Windows.zip** from the [latest release](https://github.com/drdogeDOTeth/drift-harvest-counter/releases/latest). Extract the ZIP to a normal folder and keep its files together.
2. Double-click **Start Harvest Counter.cmd**. Look for **Drift Harvest Counter** in the notification area, including under hidden icons.
3. Focus Otherside and land on a deed. The overlay shows a count and reads the deed card at the lower right. Automatic arrows appear as the client reports harvestable nodes for a recognized resource.

The overlay tracks each resource separately. Its arrow disappears on the next update after the log marks that resource’s last observed node unavailable. If the game initializes more nodes later, the arrow can return. HUD recognition has been checked at 1920 × 1080 in Windowed Fullscreen.

## Teach the overlay a new resource

If a multi-resource deed has an unrecognized icon, the overlay leaves its arrow hidden. Read that resource’s direction in the game’s deed card, then right-click the tray icon and choose **Set resource sector**, the resource name, and its direction. This shows the chosen arrow and teaches the icon when the card is readable. Choose **Show all harvestable HUD sectors** to return to automatic guidance. Learned icons are saved locally for later runs.

If the heading is hard to read, the overlay shows the resource’s cardinal direction as text. A visible resource ring can take priority over the arrows and receive yellow brackets. Turn off **Highlight visible resource markers** in the tray to keep using sector guidance.

## Local data

The overlay reads the game log under `%LOCALAPPDATA%\M2Development\Saved\Logs` and samples the visible game HUD. The count covers nodes your client has observed. Sector arrows indicate a general direction. The overlay runs locally and sends no data.

The separate **index.html** file is an optional local Drift Watchlist. Open it in your regular browser. Any reports you choose to share can be exported and imported there.
