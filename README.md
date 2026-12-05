# DPS Ghost Forever (beta)

A World of Warcraft: WoW Forever addon that lets you **race your own best
damage on every boss**, like the ghost car in a racing game.

## How it works

- When a dungeon or raid boss is pulled, two bars appear:
  - **Ghost**: your best kill on this boss, moving at that run's DPS.
  - **You**: your live damage, on the same scale.
- If your bar is ahead of the ghost, you're on pace for a new best.
- After the kill, a results panel shows **Ghost set!**, **Ghost beaten by
  X%!** or **Ghost wins by X%**.
- One ghost per boss, difficulty and spec. Only kills count.
- A timeline under the bars marks your cooldowns (30s or longer: big damage
  spells, trinkets, potions): the ghost's as faded icons, yours as you press
  them. The results compare timings, e.g. "Rapid Fire 0:15 (ghost 0:12)".
- Click a boss in the settings window to see that kill's **damage by spell**,
  like a damage meter: each spell's damage and share of your total, pet
  damage in green.

During combat WoW Forever hides exact damage numbers from addons. DPS Ghost
hands your damage straight to the bar, which the game draws, so it never reads
or compares it mid-fight. The verdict comes after combat, when the numbers are
readable again. That's also why there is no "you're ahead" sound during the
fight.

## Usage

- `/ghost` or left-click the minimap button: settings and your list of ghosts.
- `/ghost test` or right-click the minimap button: preview the race.
- `/ghost list`: all your best runs.
- `/ghost unlock` / `/ghost lock`: move the race bars.
- `/ghost probe`: record what the damage meter API returns (for bug reports).
- `/ghost reset`: delete all ghosts.

## Beta status

The live bar relies on WoW Forever's damage meter API during combat, which
hasn't been confirmed on every boss yet. Please report anything odd, with the
output of `/ghost probe`.

## Releasing

Push a version tag. Tags containing `beta` are published as betas:

```
git tag v0.3.0-beta
git push origin v0.3.0-beta
```

## License

MIT, see `LICENSE`.
