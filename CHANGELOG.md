# Changelog

## Unreleased
- Extra mobs pulled during a boss: no more "No result" when they keep you in
  combat after the kill. The addon now waits for combat to end, then uses the
  game's own record of the boss fight. If the game only has one total for the
  boss and the other mobs, it says "Other mobs - not counted".

## 1.1.2
- The race box no longer has a border.

## 1.1.1
- Two bosses pulled at once: the race no longer stops (and records the wrong
  boss) when the first one dies. It keeps going until both are dead, then
  shows "Two bosses at once - not counted": the game gives one damage total
  for the whole fight, so it can't be split fairly between the bosses.

## 1.1
- Sort "Newest first" / "Oldest first" now goes by your latest kill of each
  boss, so a boss you just killed moves to the top even when its ghost won.
- Each card also shows your last kill of that boss ("set 12-04 - last kill
  12-05 15:30") when it wasn't the kill that set the ghost.
- Smaller settings window: 3 bosses per page instead of 5.
- A long boss name no longer runs into the dates on its card; it ends in
  "..." instead, and so does a long choice in a dropdown.

## 1.0
First full release (no longer a beta).
- Standings: a new window (Standings button in the settings, or
  `/ghost standings`) ranks your best run on a boss against everyone in your
  guild and groups who has DPS Ghost Forever. Pick the instance and boss, and
  show all classes or only your class.
- Your best runs are shared with your guild and group (out of combat, a few
  messages at a time). Turn it off in the Standings window.

## 0.14 (beta)
- Renamed to DPS Ghost Forever (addon list, settings window and minimap
  tooltip). Your ghosts and settings are kept.
- Damage by spell: spell names and amounts are brighter, with a shadow, so
  they read clearly on the bars.
- The settings window, the spell breakdown and the results panel can now be
  closed during combat, with their X button or with Escape.
- The results panel after a kill now shows where the race bars were, instead
  of lower down over the action bars.

## 0.13 (beta)
- Damage by spell: click a boss's card in the settings window to open a
  damage-meter style breakdown of that kill beside the window: each spell's
  icon, damage and share of your total (top 20 spells). Pet damage is green.
  Hover a spell for its DPS. Recorded for kills from this version on.
- Cooldown times on the cards no longer overlap: a label too close to the one
  before it is skipped (hover the icon for its time).
- `/ghost probe` also checks the spell breakdown.

## 0.12 (beta)
- Boss portraits no longer show an empty square: the skull or dragon stays
  until the boss's 3D model has loaded, and loading is retried once.

## 0.11 (beta)
- Boss dropdown: when Show is Dungeons or Raids, pick a single boss (within
  the chosen instance). Defaults to All bosses.
- Boss portraits for older ghosts too: if the Forever Dungeon Journal addon
  is installed, the boss is looked up there by name.

## 0.10 (beta)
- Show, Sort and Instance are now dropdown lists in the Dungeon Journal's
  style: a dark box with a down arrow that opens a list, current choice
  checked in gold.
- All buttons in the window have the journal's dark and gold look.
- Boss portraits: each kill records which boss it was, and its card shows
  the boss's 3D portrait. Older ghosts show a skull (dungeon) or dragon (raid)
  until you kill that boss again.

## 0.9 (beta)
- New look for the settings window, in the style of Blizzard's journal and
  guide windows: round portrait icon, "Your Ghosts" header with your totals
  (bosses, best DPS, kills), section headings and gold dividers.
- Each ghost is now a card with a gold border, a dungeon or raid badge and
  its DPS rank (#1 gold, #2 silver, #3 bronze).

## 0.8 (beta)
- Instance dropdown: when Show is set to Dungeons or Raids, pick one
  instance (e.g. Stratholme or Molten Core) from a list of the ones you
  have ghosts in. Defaults to All instances; hidden when Show is All.

## 0.7 (beta)
- Potions on the timeline: drinking a potion during a boss fight is now
  recorded with the potion's own icon and name, in a blue frame (trinkets
  stay gold, spells have no frame).
- The addon learns which potions you carry at each boss pull, so even the
  last potion of a stack is recognized.
- The test race shows a sample potion.

## 0.6 (beta)
- Show and sort your ghosts in the settings window: show All, Dungeons or
  Raids, and sort by Newest, Oldest, By instance or Highest DPS.
- Each kill now records its instance (e.g. "Stratholme"), whether it was a
  dungeon or a raid, and the exact time, shown on each ghost row.
- Ghosts from earlier versions are sorted into dungeon or raid from their
  difficulty; their instance name fills in the next time you kill that boss.

## 0.5 (beta)
- Trinkets on the timeline: using an equipped trinket is now recorded, with
  the trinket's own icon and name and a gold frame so items stand out from
  spells. Before, trinkets could be missed because their cooldown belongs to
  the item, not the spell.
- The test race shows a sample trinket.

## 0.4 (beta)
- Bigger settings window. Each ghost now shows a DPS bar (scaled to your best
  ghost), its total damage and kill time, and a cooldown timeline with each
  cooldown's icon and time. Hover an icon for the spell name.
- Ghosts are listed 5 per page, with page buttons when you have more.

## 0.3 (beta)
- Cooldown marks: every spell or item you use with a cooldown of 30s or more
  (big damage spells, trinkets, potions) is saved with its time in the fight.
- New timeline under the race bars: your ghost's cooldowns as faded icons
  across the whole fight, yours added live as you press them.
- The results panel compares timings, e.g. "Rapid Fire 0:15 (ghost 0:12)".
- The test race shows sample cooldown marks.

## 0.2 (beta)
- First public beta.
- Race your best damage on each dungeon and raid boss: a see-through ghost
  bar (your best kill) against your live damage bar, on the same scale.
- One ghost per boss, difficulty and spec. Only kills count; wipes are shown
  but never saved.
- Results panel after the kill: "Ghost set!", "Ghost beaten by X%!" or
  "Ghost wins by X%". Last 10 runs kept per boss.
- Settings window and minimap button, with a list of your ghosts.
- `/ghost probe` records what the damage meter API returns, for bug reports.
