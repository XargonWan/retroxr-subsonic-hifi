## A disc and a cassette in the unit's bays, saved with the game's own ScenePersistence and put back: they come back
## seated, in the bays, and the cassette plays on. Run with tests/run_all.py (Godot through the host).
extends Node

const TYPE := "xargon.subsonic:hifi"
const SCRATCH := "user://sb_persist"
const EXPECTED_CASES := 13
const Body = preload("res://mods/xargon.subsonic/scripts/hifi_model.gd")
const Config = preload("res://mods/xargon.subsonic/scripts/sb_config.gd")

var _cases := 0
var _failed := 0


func _check(ok: bool, what: String) -> void:
	_cases += 1
	if not ok:
		_failed += 1
		print("[sb-persist] FAIL ", what)


func _ready() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _album(dir: String) -> String:
	DirAccess.make_dir_recursive_absolute(dir)
	for f: String in ["01 First.mp3", "02 Second.mp3"]:
		var h := FileAccess.open(dir + "/" + f, FileAccess.WRITE)
		h.store_8(0)
	return ProjectSettings.globalize_path(dir)


func _run() -> void:
	OS.set_environment("XENU_SB_SETTINGS", SCRATCH + "/settings.json")
	OS.set_environment("XENU_SB_CACHE", SCRATCH + "/cache")
	DirAccess.make_dir_recursive_absolute(SCRATCH + "/cache")
	DirAccess.remove_absolute(SCRATCH + "/settings.json")
	ScenePersistence.register_mod_object(TYPE, "res://mods/xargon.subsonic/scenes/subsonic_hifi.tscn", "xargon.subsonic")
	var sp := ScenePersistence.new("arcade")
	var root := Node3D.new()
	add_child(root)
	var hifi := (load("res://mods/xargon.subsonic/scenes/subsonic_hifi.tscn") as PackedScene).instantiate() as SubsonicHifi
	hifi.set_meta(ScenePersistence.MOD_TYPE_META, TYPE)
	root.add_child(hifi)
	var cam := Camera3D.new()
	root.add_child(cam)
	await _frames(3)
	var disc := (load("res://Scenes/Objects/media/audio_disc.tscn") as PackedScene).instantiate() as Node3D
	disc.set("album_path", _album(SCRATCH + "/cd"))
	disc.set("album_label", "Test Disc")
	root.add_child(disc)
	var tape := (load("res://Scenes/Objects/media/audio_cassette.tscn") as PackedScene).instantiate() as Node3D
	tape.set("album_path", _album(SCRATCH + "/tape"))
	tape.set("album_label", "Test Tape")
	root.add_child(tape)
	await _frames(2)
	hifi.set_mode(SubsonicHifi.Mode.TAPE)
	hifi.restore_media(disc)
	hifi.restore_media(tape, 0.0, 0)
	await _frames(3)
	var ids := {hifi: 0, disc: 1, tape: 2}
	var recs: Array = []
	for n: Node in [hifi, disc, tape]:
		recs.append(sp.serialize_node(n, ids[n], ids))
	_check(recs[0].get("type") == TYPE and recs[0].has("media"), "the deck is saved as the deck it is, with a medium in it (%s)" % str(recs[0].keys()))
	root.queue_free()
	await _frames(3)
	var recs_json := JSON.stringify(recs)
	# 1. closed while the cassette was PLAYING: it comes back in TAPE and plays (once there is power).
	_settings(SubsonicHifi.Mode.TAPE, true)
	var first := await _reload(sp, recs_json)
	if first.is_empty():
		_finish()
		return
	var h2: SubsonicHifi = first.h
	var d2: Node3D = first.d
	var t2: Node3D = first.t
	_check(h2.mode == SubsonicHifi.Mode.TAPE and h2._slot_tape.has_media() and h2._slot_tape.get_media() == t2, "the cassette is in the TAPE bay and the unit on TAPE")
	_check(h2.has_media_in_bay() and h2._tracks.size() == 2, "its tracks are read")
	_check(h2._tape_autoplay_pending or h2.is_playing, "it was playing when the game closed: it plays on (or will, once there is power)")
	var seat := h2.to_local(t2.global_position)
	_check(t2.is_visible_in_tree() and seat.distance_to(Vector3(Body.TAPE_AT.x, Body.TAPE_AT.y, 0.1389)) < 0.01, "the cassette stands on the door's seat (%s)" % str(seat))
	# The disc was not named by the deck's entry (it names one medium): it is put in its bay a moment after the load.
	var t := 0.0
	while not h2._slot_cd.has_media() and t < 5.0:
		await get_tree().process_frame
		t += get_process_delta_time()
	_check(h2._slot_cd.has_media() and h2._slot_cd.get_media() == d2, "the disc is put in the CD bay (%s)" % str(h2.to_local(d2.global_position)))
	first.root.queue_free()
	await _frames(3)
	# 2. closed while it was STOPPED: the cassette is in, the unit stays stopped.
	_settings(SubsonicHifi.Mode.TAPE, false)
	var stopped := await _reload(sp, recs_json)
	_check(not stopped.is_empty() and stopped.h.mode == SubsonicHifi.Mode.TAPE and stopped.h._slot_tape.has_media(), "stopped: the cassette is in its bay on TAPE")
	_check(not stopped.is_empty() and not stopped.h.is_playing and not stopped.h._tape_autoplay_pending, "and it stays stopped (it used to play whatever it was doing)")
	stopped.root.queue_free()
	await _frames(3)
	# 3. left on a Subsonic queue (NET) with a cassette in the bay: it is still on NET, the cassette waits.
	_settings(SubsonicHifi.Mode.INTERNET, false)
	var net := await _reload(sp, recs_json)
	_check(not net.is_empty() and net.h.mode == SubsonicHifi.Mode.INTERNET, "left on NET: a cassette that comes back does not take the unit over")
	_check(not net.is_empty() and net.h._slot_tape.has_media() and not net.h.is_playing and not net.h._tape_autoplay_pending, "it waits in its bay and nothing plays")
	net.root.queue_free()
	_finish()


func _finish() -> void:
	print("[sb-persist] %d cases, %d failed" % [_cases, _failed])
	if _cases != EXPECTED_CASES:
		print("[sb-persist] FAIL expected %d cases, ran %d" % [EXPECTED_CASES, _cases])
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed > 0 else 0)


## The saved settings as the previous run left them: the function, and what a CD or cassette unit was doing.
func _settings(m: int, playing: bool) -> void:
	DirAccess.remove_absolute(SCRATCH + "/settings.json")
	Config.set_value("mode", m if m != SubsonicHifi.Mode.INTERNET else null)
	if m != SubsonicHifi.Mode.INTERNET:
		Config.set_value("last", {"media": {"mode": m, "playing": playing}})


## The saved room put back through ScenePersistence: {root, h, d, t}, empty when something did not come back.
func _reload(sp: ScenePersistence, recs_json: String) -> Dictionary:
	var root2 := Node3D.new()
	add_child(root2)
	root2.add_child(Camera3D.new())
	var spawned := sp.instantiate_objects(root2, JSON.parse_string(recs_json))
	await _frames(6)
	var out := {"root": root2, "h": null, "d": null, "t": null}
	for n in spawned.values():
		if n is SubsonicHifi:
			out["h"] = n
		elif n.is_in_group("audio_cassette"):
			out["t"] = n
		elif n.is_in_group("audio_disc"):
			out["d"] = n
	if out.h == null or out.d == null or out.t == null:
		_check(false, "the unit, the disc and the cassette all come back")
		return {}
	_check(true, "the unit, the disc and the cassette all come back")
	return out
