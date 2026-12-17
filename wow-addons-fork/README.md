# DS Forever add-ons: Ryi fork rebased on Set 543

The add-ons on Freyia (`D:\Games\World of Warcraft\_forever_\Interface\AddOns\WowCompanion*`) are the
upstream DS Forever "Set 543". The fork changes from `_projects/ds-forever` (based on Set 529) were rebased onto it
on 2026-12-17. `fork-on-set543.patch` is the difference between pristine Set 543 and what is installed
(four files: WowCompanion/Bags.lua, Trail.lua, Chat.lua, WowCompanionInteract/Interact.lua). Apply it to a clean Set 543
copy with `patch -p1` from the AddOns folder.

Kept: bags "sort by type" (bags-sort1), chat `/commands` sent directly and sizable top chat strip (chat43r1/r2),
the game's own tooltips on the top screen (i193r2, tt6r1, WC.bagsTipKey).
Dropped: the soulbound trade section (i193r1). Set 543's i194 lets a bound item in its loot-trade window be traded natively.
Versions: Chat `chat45r2`, Interact `i198r1`.
The fork's own test (tools/test_bags_sort.py, test_chat_send.py, test_bags_tip.py ...) pass on the result; tests that check upstream version tags or the soulbound section fail by design.
Backup of the files as the agent installed them: `C:\Users\Ryielle\addon-backup-set543` on Freyia.
