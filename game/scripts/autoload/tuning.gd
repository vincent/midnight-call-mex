extends Node
## Every gameplay tuning value lives here (see PROTOTYPE_PLAN.md, "Key data to tune").
## Units: pixels, seconds. Scale: px_per_m pixels = 1 m (4 → 1 px/s = 0.9 km/h, 230 px/s ≈ 207 km/h).

# --- Scale ----------------------------------------------------------------
var px_per_m := 4.0               ## Overridden by the map manifest in map mode (main.gd).

# --- Ambulance driving ---------------------------------------------------
var max_speed := 230.0            ## Top forward speed (px/s).
var max_reverse_speed := 70.0
var engine_accel := 250.0         ## Forward acceleration at full throttle.
var brake_decel := 420.0
var reverse_accel := 150.0
var rolling_drag := 0.5           ## Proportional drag per second.
var coast_decel := 45.0           ## Extra slow-down when no pedal is pressed.
var turn_rate := 3.3              ## rad/s at full steering.
var turn_full_speed := 70.0       ## Speed at which steering reaches full authority.
var high_speed_turn_mult := 0.6   ## Steering multiplier at top speed (understeer).
var grip := 11.0                  ## Lateral velocity damping per second (higher = more grip).

# --- Drift (brake + steer at speed) -------------------------------------
var drift_min_speed := 110.0
var drift_grip := 1.5
var drift_turn_mult := 1.4
var drift_brake_decel := 80.0

# --- Collisions and damage -----------------------------------------------
var impact_damage_threshold := 60.0   ## Impact speed (px/s) before damage starts.
var damage_per_impact := 0.12         ## Damage points per px/s above threshold.
var max_damage_perf_loss := 0.5       ## At 100 damage, engine/top speed drop by 50 %.
var wall_bounce_min_impact := 40.0
var wall_restitution := 0.3
var min_hit_impact := 20.0            ## Closing speed below this is a push, not a hit.
var hard_hit_impact := 120.0          ## Above this, a hit counts even right after a previous one.
var contact_memory := 0.4             ## Seconds a touched object stays "in contact" (no new crash).
var traffic_slide_friction := 140.0   ## How fast a hit car slows down while sliding (px/s²).
var ambulance_mass := 1.6
var car_mass := 1.0
var microbus_mass := 2.2
var car_restitution := 0.3            ## Bounciness of vehicle-vehicle hits (0 = dead, 1 = rubber).
var ram_push := 1.0                   ## Extra multiplier on what traffic receives when rammed.
var spin_per_hit := 0.006             ## How much an off-center hit spins a car.

# --- Camera ---------------------------------------------------------------
var cam_lookahead_time := 0.4
var cam_lookahead_max := 80.0
var cam_smoothing := 5.0
var shake_per_impact := 0.04
var shake_max := 4.0
var cam_zoom_levels: Array[float] = [0.5, 0.75, 1.0, 1.5, 2.0]   ## PgUp / PgDn step through these.
var cam_zoom_reset_speed := 40.0      ## Driving faster than this (px/s) eases the zoom back to 1.
var cam_zoom_reset_rate := 1.5        ## Zoom units per second while easing back.
var cam_zoom_smoothing := 6.0

# --- Shift and calls (M2) -------------------------------------------------
var shift_length := 600.0             ## Real seconds for a full 22:00 → 06:00 shift.
var first_call_delay := 3.0
var call_gap_min := 6.0               ## Seconds between a finished call and the next one.
var call_gap_max := 12.0
var call_gap_distance := 800.0        ## ...and the ambulance must also drive this far (px) before the next one.
var call_min_distance := 525.0        ## New calls appear at least this far from the ambulance...
var call_max_distance := 4800.0       ## ...and at most this far (straight line, px). On the city map, 1200 m
                                      ## straight is ~2 km of driving.
var call_time_base := 35.0            ## Seconds before another ambulance takes the call...
var call_time_per_px := 0.04          ## ...plus this much per px of distance.
var arrival_radius := 24.0
var arrival_max_speed := 30.0         ## Must (almost) stop inside the marker.

# --- Patient and pay -----------------------------------------------------
var cpr_bpm := 110.0
var cpr_beats := 16
var cpr_fail_below := 0.35            ## CPR accuracy under this = patient lost.
var critical_below := 60.0            ## Health under this = critical.
var health_drain_stable := 0.4        ## Health lost per second on the way to hospital.
var health_drain_critical := 1.0
var patient_impact_threshold := 40.0  ## Crashes harder than this hurt the patient...
var patient_impact_damage := 0.15     ## ...by this much per px/s above threshold.
var par_speed := 140.0                ## Expected average speed to the hospital (for the time bonus).
var par_slack := 8.0
var base_pay := 800
var pay_per_health := 12.0            ## A 100 %-health patient adds $1,200.
var max_time_bonus := 600

# --- Rival ambulance (M3) -------------------------------------------------
var rival_enabled := true
var rival_reaction_min := 1.5     ## Seconds before the rival reacts to a dispatch.
var rival_reaction_max := 4.0
var rival_speed_mult := 0.92      ## Engine/top speed vs the player.
var rival_cruise_speed := 200.0
var rival_corner_speed := 85.0    ## Corners taken faster than the bot = more crashes.
var rival_load_time := 3.0        ## Seconds loading the patient after winning a call.
var rival_repair_rate := 3.0      ## Damage points repaired per second while at base.
var rival_respawn_after := 8.0    ## Stuck this long and off-screen → teleported back on the road.

# --- Traffic --------------------------------------------------------------
var traffic_count := 28
var traffic_speed := 70.0
var traffic_speed_variance := 15.0
var siren_radius := 140.0
var siren_yield_chance := 0.7     ## Pull over and slow down.
var siren_freeze_chance := 0.2    ## Panic and stop dead. The rest ignore you.
var honk_after_blocked := 2.5     ## Seconds blocked before honking and nudging forward.


## Conversions for display (HUD, radio, reports).
func kmh(px_per_s: float) -> float:
	return px_per_s / px_per_m * 3.6


func meters(px: float) -> float:
	return px / px_per_m
