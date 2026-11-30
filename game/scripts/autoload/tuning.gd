extends Node
## Every gameplay tuning value lives here (see PROTOTYPE_PLAN.md, "Key data to tune").
## Units: pixels, seconds. 1 px/s ≈ 0.5 km/h on the HUD.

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
var ram_push := 1.1                   ## How hard the ambulance shoves traffic.

# --- Camera ---------------------------------------------------------------
var cam_lookahead_time := 0.4
var cam_lookahead_max := 80.0
var cam_smoothing := 5.0
var shake_per_impact := 0.04
var shake_max := 6.0

# --- Traffic --------------------------------------------------------------
var traffic_count := 28
var traffic_speed := 70.0
var traffic_speed_variance := 15.0
var siren_radius := 140.0
var siren_yield_chance := 0.7     ## Pull over and slow down.
var siren_freeze_chance := 0.2    ## Panic and stop dead. The rest ignore you.
var honk_after_blocked := 2.5     ## Seconds blocked before honking and nudging forward.
