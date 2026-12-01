extends Node
## Global run state. Fuel, day and debt arrive in M4.

const SHIFT_START_HOUR := 22   ## The shift runs 22:00 → 06:00.
const SHIFT_HOURS := 8

var player: Node2D = null
var money := 0                 ## MXN
var shift_time := 0.0          ## Seconds since the shift started.
var calls_done := 0
var calls_lost := 0


## In-game clock, e.g. "23:42". The whole shift (Tuning.shift_length seconds) maps to 8 hours.
func clock_text() -> String:
	var minutes := int(clampf(shift_time / Tuning.shift_length, 0.0, 1.0) * SHIFT_HOURS * 60.0)
	var h := (SHIFT_START_HOUR + minutes / 60) % 24
	return "%02d:%02d" % [h, minutes % 60]


static func money_text(amount: int) -> String:
	var s := str(absi(amount))
	var out := ""
	while s.length() > 3:
		out = "," + s.substr(s.length() - 3) + out
		s = s.substr(0, s.length() - 3)
	return ("-$" if amount < 0 else "$") + s + out
