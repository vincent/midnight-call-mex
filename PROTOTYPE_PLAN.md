# Midnight Call MEX — Prototype Plan

See `CONCEPT.md` for the full game concept.

## Goal

Answer **one question** as cheaply as possible:

> **Is a 10-minute shift — driving, racing a rival, a patient mini-game, getting paid, worrying about the debt — fun?**

Everything else (crew, playstyles, districts, ads, story) waits until the answer is "yes."

### The prototype must prove
1. **Driving is fun on its own** — 5 minutes of driving with no goal is already enjoyable.
2. **Racing a rival to a call creates tension** — it's not just "follow the arrow."
3. **A patient mini-game breaks the rhythm in a good way** — not an annoying interruption.
4. **The debt creates pressure** — the player feels "one more shift, I need the money."

### Explicitly out of scope
Real CDMX map, final art, voices, crew, the three reputations, favors, hospitals' respect, ads, story, loan shark dialogue beyond one screen, mobile controls, save system, menus beyond the bare minimum.

---

## Tech choices

| | Choice | Why |
|---|---|---|
| Engine | **Godot 4** (GDScript) | Free, excellent 2D and pixel-art support, exports to PC now and Android/iOS later, lightweight (runs on old laptops) |
| Resolution | 480×270 internal, integer-scaled | Pixel-perfect, readable top-down |
| Art | Placeholder: colored rectangles + a free/CC0 pixel tileset | Test feel, not looks |
| Input | Keyboard + gamepad, **only steer / gas / brake / one action button** | Keeps a future mobile port possible |
| Version control | git | |

---

## Status

| Milestone | Status |
|---|---|
| M0 — Setup | ✅ Done (Godot 4.7.2, input map in code, 480×270 pixel-perfect) |
| M1 — Driving feel | ✅ Playtested: driving approved; crash jitter and light cones fixed |
| M2 — Call loop | 🟡 Built and tested automatically, **needs hands-on playtest** |
| M3 — The rival | 🟡 Built and tested automatically, **needs hands-on playtest** |
| M4–M5 | Not started |

M1 implementation notes:
- District is generated in code (`scripts/world/district.gd`): 6×6 blocks, avenue, plaza with fountain, alleys.
- Night lighting is faked with additive glows (cheap on old hardware): sodium streetlights, shop neons, headlight cones.
- Drift = brake + steer at speed (no extra handbrake button, to keep 4 inputs).
- Traffic: 28 cars (regular, pink-and-white taxis, microbuses) on a road graph; they stop when blocked, honk, then nudge forward; when blocked by the ambulance they overtake via the opposite lane. Siren: 70 % pull over, 20 % freeze, 10 % ignore (microbuses yield half as often).
- Collisions: sparks, screen shake, procedural bump sound, damage → up to −50 % engine power, visible dents.
- Sounds are synthesized placeholders (engine, siren wail, horn, bump).

M2 implementation notes:
- Calls are auto-accepted (keeps 4 inputs; choosing between calls can come later). Dispatch radio in Spanish + English subtitle, real Centro street names, 12 situations in `data/calls.json`.
- Navigation: edge-of-screen arrow with distance, minimap, pulsing stop marker with the patient and a waving relative.
- Stop inside the marker (< 15 km/h) → CPR rhythm mini-game (world paused): 16 compressions at 110 bpm, Space / X / click / tap. Off-beat presses cost points. Accuracy < 35 % = patient lost; otherwise health 25–100, critical under 60.
- Transport: health drains (faster if critical) and drops on hard crashes. Pay =  base +  per health point + up to  speed bonus.
- Calls expire if you take too long (another unit takes it). One hospital, "Hospital General del Centro", with a marked ambulance bay.
- The shift clock (22:00 → 06:00 over 10 min) pauses during the mini-game.

M3 implementation notes:
- Rival "Ambulancias Ángel" (yellow, blue stripes) is a full Ambulance driven by an `Autopilot` (A* route on the road graph, right lane, corner braking, reverse when stuck). Same physics as the player: rammable, takes damage, gets slower; repairs only at its base.
- Hears each dispatch after 1.5–4 s, races with siren (traffic yields to it too). Fast but dumb in traffic; never uses alleys.
- If it arrives first: call lost, with a rotating dark-humor line ("Se lo llevaron los de Ambulancias Ángel…"). Then it loads the patient, drives to the hospital, returns to base.
- If it is busy with its own patient, the next call is a free run (with the old "another unit" timeout); it joins late if it frees up.
- HUD: race status ("76 m · Ángel a 322 m", red when it is closer), blue edge marker and minimap arrow for the rival.
- Ambulance-vs-ambulance collisions use the same mass/momentum model (with spin).
- Traffic gridlock breaker: cars jammed against each other twice in a row briefly drive through other traffic.
- Balance check (bot vs rival, 4 min): the bot wins ~75 % of races. A human will lose more; tune `rival_*` in tuning.gd.

## Milestones

Sizes are rough for one person working part-time. Each milestone ends with a playable build and a **"done when"** check.

### M0 — Setup (½ day)
- Godot project, git repo, folder structure, pixel-perfect window settings, input map.
- **Done when:** an empty scene opens at the right scale with keyboard and gamepad mapped.

### M1 — Driving feel (≈1 week) ⭐ most important
- Ambulance with arcade top-down physics: acceleration, braking, grip vs. drift, handbrake turn.
- Camera with look-ahead in the direction of travel, light screen shake on impact.
- One blockout district (~6×6 city blocks): streets, alleys, a plaza, one wide avenue, buildings as solid walls.
- Simple traffic: cars following lanes, stopping when blocked.
- **Siren:** toggle; nearby traffic tries to pull over (badly).
- Collision feedback: bump sound, sparks, damage counter.
- **Done when:** driving around for 5 minutes with no goal feels good. **If not, iterate here before anything else.**

### M2 — The call loop (≈1 week)
- Dispatch: a call pops up (radio text + beep) with a location in the district.
- Navigation: edge-of-screen arrow + minimap.
- Arrival zone → transition to **CPR rhythm mini-game** (separate screen: hit the button on the beat; result = patient stable / critical / lost).
- Drive to **one hospital** → payout (more for stable patients, time bonus).
- HUD: money, shift clock, current call.
- **Done when:** a full call (accept → drive → CPR → hospital → paid) works end-to-end.

### M3 — The rival (≈1 week)
- One rival AI ambulance using a road graph (A* on intersections) toward the same call.
- Rival is fast but dumb in traffic; the player can ram it, block it, cut through alleys.
- If the rival arrives first → short sad/funny beat ("Se lo llevaron los de Ambulancias Ángel…") → call lost.
- **Done when:** losing a call to the rival feels unfair *in a fun way* and winning feels earned.

### M4 — Attrition, shift and debt (≈1 week)
- **Fuel** drains while driving; a gas station in the district (costs money and time).
- **Damage** from collisions → performance loss → at threshold, a **breakdown event** (quick mini-game: kick-start / jump-start, ~10 s).
- **Shift:** 10-minute timer; calls spawn at intervals; end-of-shift summary (calls, earnings, costs).
- **Garage screen** between shifts: repair, refuel (with money).
- **Compressed week:** 3 shifts → loan shark payment screen. Can't pay → repossession → "GAME OVER" → restart.
- **Done when:** a full 3-shift run can be won or lost, and losing is the player's fault.

### M5 — Second mini-game + playtest (≈1 week)
- Add **one more mini-game** to test variety: *getting through the crowd* (top-down mini-maze with a stretcher, separate screen) or *convincing the family* (quick dialogue choice with timer).
- Call variety via combination: 3 situations × 3 locations × 2 complications (e.g., blocked street forcing a detour, rival already on scene).
- Tuning pass: money, fuel, damage, call frequency, debt amount.
- **Playtest** with 3–5 people who haven't seen the game (see below).
- **Done when:** playtest done and notes written.

**Total: ≈5–6 weeks part-time.**

---

## Playtest questions

Watch silently first, then ask:
1. After the first shift: "Do you want to play another one?" (the key metric)
2. What was the most fun moment? The most annoying?
3. Was driving fun? Did you get lost?
4. How did losing a call to the rival feel?
5. Did you feel the debt pressure? When?
6. Did the mini-game feel like part of the game or an interruption?

Measure: % of players who start a 2nd shift voluntarily; calls won vs. lost to the rival; how often players crash; time spent in mini-games vs. driving.

## Decision after the prototype

| Result | Next step |
|---|---|
| Driving fun + loop fun | Vertical slice: one real recognizable district, pixel art pass, crew, 2 reputations |
| Driving fun, loop flat | Rework the loop (more rival interaction, more varied calls) before building more |
| Driving not fun | Stop and fix driving; everything depends on it |

---

## Suggested project structure

```
midnight-call-mex/
├── CONCEPT.md
├── PROTOTYPE_PLAN.md
└── game/                    # Godot project
    ├── project.godot
    ├── scenes/
    │   ├── world/           # district, traffic, hospital, gas station
    │   ├── vehicles/        # ambulance, rival, traffic car
    │   ├── minigames/       # cpr, crowd, family
    │   └── ui/              # hud, dispatch, garage, debt screen
    ├── scripts/
    │   ├── autoload/        # GameState (money, fuel, damage, day), CallManager
    │   └── ...
    ├── assets/              # placeholder sprites, tiles, sfx
    └── data/                # call parts (situations, locations, complications) as JSON/.tres
```

## Key data to tune (single config file)

Money per call, time bonus, fuel consumption, fuel price, repair price per damage point, breakdown threshold, call spawn interval, shift length, debt amount, rival speed.
