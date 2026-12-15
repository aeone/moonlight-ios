# WoW Forever companion helper (T3)

Read-only. Tails WoW Forever's `Logs/General.log`, reassembles the WCB1 documents DS Forever's add-ons write there,
serves `/` (page: zone, buffs/debuffs, party, quests) and `/state.json` on port 8744 for Instruments mode in the iOS fork.
Writes nothing to the game folder.

On Freyia: `C:\Users\Ryielle\wow_helper.py`, started by the scheduled task "WoW companion helper" (`Start-ScheduledTask`),
firewall rule "WoW companion helper 8744" (LocalSubnet, 100.64.0.0/10, 10.0.0.0/8). Address on Nyra: `http://100.117.150.48:8744/`.
Needs DS Forever's add-ons in `_forever_/Interface/AddOns` (already installed there); health/power/cooldowns are not in their data.
