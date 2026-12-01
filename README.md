# Midnight Call MEX

Night-shift private ambulance survival in pixel-art Mexico City.

- `CONCEPT.md` — game concept and decisions
- `PROTOTYPE_PLAN.md` — prototype milestones
- `game/` — Godot 4 project

## Run the prototype

1. Install **Godot 4.7** (standard build, not .NET): https://godotengine.org/download
2. Open Godot → **Import** → select `game/project.godot`.
3. Press **F5** to play.

## Controls

| Action | Keyboard | Gamepad |
|---|---|---|
| Gas | W / ↑ | RT or A |
| Brake / reverse | S / ↓ | LT or B |
| Steer | A D / ← → | Left stick / D-pad |
| Drift | Brake + steer at speed | LT + stick |
| Siren / CPR compression | Space | X |
| Reset car | R | Back |
| Debug overlay | F1 | |
| Quit | Esc | |

Keys use physical positions: on AZERTY, use ZQSD.

## Tuning

Every gameplay value (speed, grip, drift, damage, camera, traffic) is in
`game/scripts/autoload/tuning.gd`. Change a value, press F5, drive.

## Automated checks

```sh
cd game
# 2-minute scripted drive + report (speed, drift, crashes, traffic jams)
godot --headless -- --autodrive --quit-after=7200
# Ramming test: push a parked car, report crash events, jitter, spin, camera shake
godot --headless -- --scenario=ram --quit-after=360
# Full gameplay: bot drives the ambulance for real (route-following) and races the rival
godot --headless -- --scenario=preview --quit-after=14400
# Idle player: the rival should take every call
godot --headless -- --scenario=idle --quit-after=7200
# Ram the parked rival (ambulance-vs-ambulance collisions)
godot --headless -- --scenario=ram-rival --quit-after=360
# Call loop: teleports to each objective; "call" = perfect CPR, "call-bad" = random mashing
godot --headless -- --scenario=call --quit-after=3600
godot --headless -- --scenario=call-bad --quit-after=3000
# Screenshot (needs a display)
godot -- --autodrive --screenshot=/tmp/shot.png --screenshot-frame=170 --quit-after=175
```
