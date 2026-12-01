extends Node
## Placeholder sound effects synthesized at startup (no audio assets needed yet).

const RATE := 22050

var _streams := {}
var _pool: Array[AudioStreamPlayer] = []


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS   # mini-games play sounds while the world is paused
	_streams["bump"] = _make(_bump(0.22), false)
	_streams["horn"] = _make(_horn(0.3), false)
	_streams["siren"] = _make(_siren(1.6), true)
	_streams["engine"] = _make(_engine(), true)
	_streams["tick"] = _make(_tone(1600.0, 0.025, 0.25), false)
	_streams["beep"] = _make(_tone(1000.0, 0.09, 0.35), false)
	_streams["miss"] = _make(_tone(180.0, 0.12, 0.35, true), false)
	_streams["flatline"] = _make(_tone(1000.0, 1.6, 0.25), false)
	_streams["cash"] = _make(_concat([_tone(1318.5, 0.07, 0.3), _tone(1760.0, 0.16, 0.3)]), false)
	_streams["radio"] = _make(_radio(), false)
	for i in 8:
		var p := AudioStreamPlayer.new()
		add_child(p)
		_pool.append(p)


func stream(sound: String) -> AudioStream:
	return _streams[sound]


func play(sound: String, volume_db := 0.0, pitch := 1.0) -> void:
	for p in _pool:
		if not p.playing:
			p.stream = _streams[sound]
			p.volume_db = volume_db
			p.pitch_scale = pitch
			p.play()
			return


func _make(samples: PackedFloat32Array, loop: bool) -> AudioStreamWAV:
	var data := PackedByteArray()
	data.resize(samples.size() * 2)
	for i in samples.size():
		data.encode_s16(i * 2, int(clampf(samples[i], -1.0, 1.0) * 32767.0))
	var s := AudioStreamWAV.new()
	s.format = AudioStreamWAV.FORMAT_16_BITS
	s.mix_rate = RATE
	s.stereo = false
	s.data = data
	if loop:
		s.loop_mode = AudioStreamWAV.LOOP_FORWARD
		s.loop_begin = 0
		s.loop_end = samples.size()
	return s


## Simple tone with short fade in/out. `square` for a harsher buzz.
func _tone(freq: float, dur: float, vol: float, square := false) -> PackedFloat32Array:
	var n := int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := minf(1.0, t * 200.0) * minf(1.0, (dur - t) * 60.0)
		var s := sin(TAU * freq * t)
		out[i] = (signf(s) * 0.6 if square else s) * vol * env
	return out


func _concat(parts: Array) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for p: PackedFloat32Array in parts:
		out.append_array(p)
	return out


## Radio squelch: static burst then a short "roger" beep.
func _radio() -> PackedFloat32Array:
	var noise := PackedFloat32Array()
	var n := int(0.18 * RATE)
	noise.resize(n)
	var last := 0.0
	for i in n:
		last = lerpf(last, randf_range(-1.0, 1.0), 0.35)   # crude low-pass
		noise[i] = last * 0.5 * (1.0 - float(i) / n)
	return _concat([noise, _tone(1800.0, 0.06, 0.2)])


## Crash: noise burst + low thump.
func _bump(dur: float) -> PackedFloat32Array:
	var n := int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / n
		var noise := randf_range(-1.0, 1.0) * pow(1.0 - t, 4.0) * 0.7
		var thump := sin(TAU * 55.0 * i / RATE) * pow(1.0 - t, 2.0) * 0.6
		out[i] = noise + thump
	return out


## Car horn: two detuned square waves.
func _horn(dur: float) -> PackedFloat32Array:
	var n := int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var t := float(i) / RATE
		var env := minf(1.0, t * 60.0) * minf(1.0, (dur - t) * 30.0)
		var a := signf(sin(TAU * 392.0 * t))
		var b := signf(sin(TAU * 466.0 * t))
		out[i] = (a + b) * 0.18 * env
	return out


## Siren "wail": rising/falling sweep. Phase is scaled so the loop is seamless.
func _siren(dur: float) -> PackedFloat32Array:
	var n := int(dur * RATE)
	var incs := PackedFloat32Array()
	incs.resize(n)
	var total := 0.0
	for i in n:
		var t := float(i) / n
		var f := 650.0 + 650.0 * (0.5 - 0.5 * cos(TAU * t))
		incs[i] = TAU * f / RATE
		total += incs[i]
	var k := (roundf(total / TAU) * TAU) / total
	var out := PackedFloat32Array()
	out.resize(n)
	var ph := 0.0
	for i in n:
		ph += incs[i] * k
		var s := sin(ph)
		out[i] = (s * 0.5 + signf(s) * 0.12) * 0.55
	return out


## Engine: 50 Hz saw + 100 Hz sine, exactly 10 periods so it loops cleanly.
func _engine() -> PackedFloat32Array:
	var period := RATE / 50
	var n := period * 10
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var ph := float(i % period) / period
		out[i] = ((ph * 2.0 - 1.0) * 0.3 + sin(TAU * ph * 2.0) * 0.3) * 0.6
	return out
