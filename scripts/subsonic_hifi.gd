## SubsonicHifi -- the object. A RetroAudioPlayer (the shared deck: transport, PCM into line out / PHONES,
## power, netplay host authority) with no tray and no disc: its "album" is a queue of Subsonic tracks, or one
## radio station, handed to the base as `_tracks`.
##
## LIBRARY: the base plays `_tracks` as local files, so a track is downloaded into the cache first (sb_cache.gd)
## and `_tracks` holds the cache paths; `play()` is the one gate every path goes through (PLAY, NEXT, an advance
## at the end of a track), so it fetches what is missing and plays when it has come. The next track is fetched
## ahead. RADIO: `_tracks` is the stream's address, which libVLC opens as it opens a file (the base hands it
## through `globalize_path`, which leaves a URL alone).
##
## What is on is ASKED (`now_playing()`), never announced into the world as text.
##
## Netplay is not wired: remote media are not transferred, and the base's host push assumes a seated disc or tape.
## A peer has an empty queue, so the base ignores the host's track change. OWED.
class_name SubsonicHifi
extends RetroAudioPlayer

const Api = preload("res://mods/xargon.subsonic/scripts/sb_api.gd")
const Radio = preload("res://mods/xargon.subsonic/scripts/radio.gd")
const Config = preload("res://mods/xargon.subsonic/scripts/sb_config.gd")
const Cache = preload("res://mods/xargon.subsonic/scripts/sb_cache.gd")
const Client = preload("res://mods/xargon.subsonic/scripts/sb_client.gd")
const Central = preload("res://mods/xargon.subsonic/scripts/sb_central.gd")
const OptionsPanel = preload("res://mods/xargon.subsonic/scripts/hifi_options_panel.gd")
const Body = preload("res://mods/xargon.subsonic/scripts/hifi_model.gd")
const Browser = preload("res://mods/xargon.subsonic/scripts/hifi_browser.gd")
const ScreenScene = preload("res://mods/xargon.subsonic/scenes/hifi_screen.tscn")
const ViewportScene = preload("res://addons/godot-xr-tools/objects/viewport_2d_in_3d.tscn")

enum Source { NONE, LIBRARY, RADIO, MEDIA }
## The three functions MODE steps through. The values are the order of the keys' LEDs (Body.LED_NAMES) and are SAVED.
## The functions, as the MODE key steps through them. RADIO is written FM on the unit (RADIO does not fit under its LED);
## the values are saved, so a new function goes at the end.
enum Mode { CD, TAPE, INTERNET, RADIO }
const MODE_NAMES := ["CD", "TAPE", "NET", "FM"]
const SnapHighlightScript = preload("res://Scripts/Objects/highlights/snap_highlight.gd")
const SnapZoneScene = preload("res://addons/godot-xr-tools/objects/snap_zone.tscn")

## Something the screen shows changed: the queue, the status, the station's now-playing, the login.
signal state_changed

const RADIO_POLL_SECONDS := 10.0
const RADIO_RETRIES := 3
## How long after a dropped stream the retry waits.
const RADIO_RETRY_SECONDS := 2.0

var client: Node = null
var cache: RefCounted = null
var source := Source.NONE
var mode := Mode.INTERNET
## The retro LCD look (washed out, a pixel grid): the TAB menu's switch.
var lcd_filter := true
var queue: Array = []
var station: Dictionary = {}
## AzuraCast's now-playing for the station on air ({} for a station that publishes none).
var radio_info: Dictionary = {}
## REPEAT: 0 off, 1 the queue, 2 the track. SHUFFLE picks the next track at random among those not yet played.
const REPEAT_NAMES := ["off", "all", "one"]
var shuffle := false
var repeat := 0
## "" or a word for the screen: LOADING, NO LINK, ERROR ...
var status := ""
## Library tracks are asked of the server raw; with a format here (mp3) it transcodes, capped at `transcode_kbps`.
var transcode_format := ""
var transcode_kbps := 0

## The LCD's pages and what a press does; the screen draws it.
var browser: RefCounted = null
## The cover of what plays (a small texture), or null.
var cover: Texture2D = null
## Triangles the body draws (a test holds it to a budget).
var body_triangles := 0

## A word the screen shows for a moment (the VOLUME knob's setting); "" when there is none.
var osd := ""
var _slot_cd: MediaSlot = null
var _slot_tape: MediaSlot = null
var _tape_door: DeckDrawer = null
## What NET and FM were each left on (the queue; the station), taken up again when the function comes back.
var _net_source := Source.NONE
var _fm_source := Source.NONE
var _mode_ready := false
var _screen: Node3D = null
var _covers := {}
var _tick: Timer = null
var _rng := RandomNumberGenerator.new()
var _played := {}               # queue indices played in this shuffle round
var _radio_art_url := ""
var _radio_info_msec := 0
## When the stream of the track playing was opened (0: it was played from the cache).
var _stream_started_msec := 0
var _loading_idx := -1
var _downloading := {}
var _radio_timer: Timer = null
## What was playing when the unit was last used (Config "last": {"net": {queue, track, pos, playing}, "fm": {station,
## playing}}), loaded on start and taken up once the unit has power: {"mode", "pos", "playing"}. Empty when there is none.
var _resume := {}
## What a CD or cassette unit was doing when it was last used (Config "last": {"media": {"mode", "playing"}}), kept until a
## medium that comes back with the room has taken it up (or a few seconds pass): {"mode", "playing"}. Empty when none.
var _restore_play := {}
## True while the room's save is putting a medium back in a bay: that is not the player choosing it, so it neither changes
## the function nor starts it playing (the saved state decides).
var _restoring := false
var _restore_ticks := 15
## A sign-in is on its way; and why the last one was refused (shown by the menu).
var _signing_in := false
var _tape_autoplay_pending := false
var _adopt_ticks := 8
var sign_in_error := ""
var _memory_timer: Timer = null
var _memory_sig := ""
var _memory_msec := 0
## How often the position is written down while something plays (s).
const MEMORY_SECONDS := 10
var _radio_retries := 0
var _radio_wanted := false


## The scene is the base CD player's: its tray-era keys and its model go before the deck's own @onready lookups run
## (a node freed here is never found, so the base wires only what stays).
func _enter_tree() -> void:
	for n: String in ["OpenButton", "RepeatButton", "ShuffleButton", "Model"]:
		var c := get_node_or_null(n)
		if c != null:
			remove_child(c)
			c.queue_free()
	if get_node_or_null("Model") == null:
		var model := Node3D.new()
		model.name = "Model"
		add_child(model)
		move_child(model, 0)


func _ready() -> void:
	# The base deck wants a media group; nothing is ever seated here, the queue is the medium.
	_media_group = "subsonic_queue"
	# The game saves anything it stamped as a mod's object as a bare prop (its pose and nothing else), which would leave
	# the discs and cassettes in the bays out of the room's save. Without the stamp it is saved as the deck it is (a
	# RetroAudioPlayer, under deck_save_type()), with the medium in it, and loaded back through the same type.
	if has_meta(&"mod_object_type"):
		remove_meta(&"mod_object_type")
	super._ready()
	add_to_group("subsonic_hifi")
	# libVLC says when a stream cannot be opened; the base deck listens only for the end of a track.
	if _vlc != null and _vlc.has_signal("error"):
		_vlc.connect("error", _on_vlc_error)
	client = Client.new()
	client.name = "SubsonicClient"
	add_child(client)
	cache = Cache.open(Config.cache_dir(), Config.cache_bytes())
	var s := Config.load_all()
	client.configure(str(s.get("server", "")), str(s.get("user", "")), str(s.get("token", "")), str(s.get("salt", "")))
	set_quality(int(s.get("quality_kbps", 0)), false)
	shuffle = bool(s.get("shuffle", false))
	repeat = clampi(int(s.get("repeat", 0)), 0, 2)
	lcd_filter = bool(s.get("lcd_filter", true))
	if client.has_login():
		refresh_server_stations.call_deferred()
	client.auth_failed.connect(func() -> void:
		print("[Subsonic] %s: the server no longer accepts the saved login" % name)
		status = "SIGN IN"
		state_changed.emit())
	_radio_timer = Timer.new()
	_radio_timer.wait_time = RADIO_POLL_SECONDS
	_radio_timer.one_shot = false
	_radio_timer.timeout.connect(_poll_radio)
	add_child(_radio_timer)
	_load_memory(s)
	set_mode(int(s.get("mode", Mode.INTERNET)), false)
	_apply_memory()
	_memory_timer = Timer.new()
	_memory_timer.wait_time = 1.0
	_memory_timer.timeout.connect(_memory_tick)
	add_child(_memory_timer)
	_memory_timer.start()
	print("[Subsonic] %s: ready (server %s, %s, cache %d MB, vlc %s)" % [name,
		client.base if not client.base.is_empty() else "none",
		"signed in" if client.has_login() else "not signed in", int(s["cache_mb"]), _vlc != null])


# --- what was playing ------------------------------------------------------------------------------------
#
# A disc or a cassette is remembered by the game (the medium is saved in the room, a tape with its place on it). The
# queue and the station are this unit's own, so it writes them down itself, in its settings: the queue with the track on
# and how far into it, the station, and whether it was playing. On the next start the function it was on takes them up
# and, once there is power, carries on from there.

## Read what was kept for the function the unit starts on (before set_mode builds the track list from the queue).
func _load_memory(s: Dictionary) -> void:
	_resume = {}
	var last: Variant = s.get("last", null)
	if not (last is Dictionary):
		return
	var m := int(s.get("mode", Mode.INTERNET))
	var media: Variant = (last as Dictionary).get("media", null)
	if (m == Mode.TAPE or m == Mode.CD) and media is Dictionary and int((media as Dictionary).get("mode", -1)) == m:
		_restore_play = {"mode": m, "playing": bool((media as Dictionary).get("playing", false))}
		print("[Subsonic] %s: remembers the %s (%s)" % [name, MODE_NAMES[m], "was playing" if bool(_restore_play["playing"]) else "was stopped"])
	if m == Mode.INTERNET and (last as Dictionary).get("net") is Dictionary:
		var net: Dictionary = (last as Dictionary)["net"]
		var q := Config.clean_queue(net.get("queue", []))
		if q.is_empty():
			return
		queue = q
		station = {}
		_net_source = Source.LIBRARY
		_resume = {"mode": m, "track": clampi(int(net.get("track", 0)), 0, q.size() - 1),
			"pos": maxf(0.0, float(net.get("pos", 0.0))), "playing": bool(net.get("playing", false))}
	elif m == Mode.RADIO and (last as Dictionary).get("fm") is Dictionary:
		var fm: Dictionary = (last as Dictionary)["fm"]
		var st := Radio.make_station(str((fm.get("station", {}) as Dictionary).get("name", "")) if fm.get("station") is Dictionary else "",
			str((fm.get("station", {}) as Dictionary).get("url", "")) if fm.get("station") is Dictionary else "")
		if st.is_empty():
			return
		station = st
		_fm_source = Source.RADIO
		_resume = {"mode": m, "pos": 0.0, "playing": bool(fm.get("playing", false))}
	if not _resume.is_empty():
		print("[Subsonic] %s: remembers %s (%s)" % [name, "a queue of %d" % queue.size() if m == Mode.INTERNET else "a station",
			"was playing" if bool(_resume["playing"]) else "was stopped"])


## After set_mode has taken the function up: the track it was on.
func _apply_memory() -> void:
	if not _resume.is_empty() and mode == Mode.INTERNET and source == Source.LIBRARY:
		_track_idx = int(_resume.get("track", 0))


## Once there is power: carry on from where it was. What was stopped stays loaded, and PLAY takes up the place.
func _resume_if_due() -> void:
	if _resume.is_empty() or not _mode_ready or not mains_live():
		return
	var r := _resume
	_resume = {}
	if int(r["mode"]) != int(mode) or is_playing:
		return
	if mode == Mode.INTERNET and source == Source.LIBRARY:
		_resume_at = float(r["pos"]) if float(r["pos"]) > 3.0 else 0.0
		if bool(r["playing"]) and client.has_login():
			print("[Subsonic] %s: carrying on with track %d of %d at %d s" % [name, _track_idx + 1, queue.size(), int(r["pos"])])
			play()
		else:
			print("[Subsonic] %s: track %d of %d is loaded, PLAY takes it up at %d s" % [name, _track_idx + 1, queue.size(), int(r["pos"])])
	elif mode == Mode.RADIO and source == Source.RADIO and not station.is_empty() and bool(r["playing"]):
		print("[Subsonic] %s: carrying on with %s" % [name, station.get("name", "?")])
		play_station(station)


func _memory_tick() -> void:
	_resume_if_due()
	# Right after a load: media that came back loose are put in their bays (a few seconds, the room spawns in turns).
	if _adopt_ticks > 0:
		_adopt_ticks -= 1
		_adopt_loose_media()
	# A cassette that was meant to play when it was loaded and found no power plays once there is.
	if _tape_autoplay_pending:
		if is_playing or (mode != Mode.TAPE and mode != Mode.CD) or not has_media_in_bay():
			_tape_autoplay_pending = false
		elif mains_live():
			_tape_autoplay_pending = false
			_log_event("power is on: the %s plays" % MODE_NAMES[mode])
			play()
	# What was kept for a medium is not overwritten while it waits for the room to bring the medium back.
	if not _restore_play.is_empty():
		_restore_ticks -= 1
		if _restore_ticks <= 0:
			print("[Subsonic] %s: no medium came back for the %s: its saved state is dropped" % [name, MODE_NAMES[int(_restore_play["mode"])]])
			_restore_play = {}
	if not _mode_ready or not _resume.is_empty() or not _restore_play.is_empty() or _tape_autoplay_pending:
		return
	var playing := is_playing and not _paused
	var sig := "%d|%d|%d|%s|%d|%d" % [mode, source, _track_idx, str(station.get("url", "")), int(playing), queue.size()]
	if sig != _memory_sig or (playing and Time.get_ticks_msec() - _memory_msec >= MEMORY_SECONDS * 1000):
		_save_memory(sig)


## Write down what is on now, for the function the unit is on (CD and TAPE are the game's own to remember).
func _save_memory(sig := "") -> void:
	_memory_sig = sig
	_memory_msec = Time.get_ticks_msec()
	var s := Config.load_all()
	var last: Dictionary = s.get("last", {}) if s.get("last") is Dictionary else {}
	var playing := is_playing and not _paused
	if mode == Mode.INTERNET and source == Source.LIBRARY and not queue.is_empty():
		var w := Config.window_queue(queue, _track_idx)
		var prev: Dictionary = last.get("net", {}) if last.get("net") is Dictionary else {}
		var pos := _vlc_time_sec() if is_playing else (float(prev.get("pos", 0.0)) if int(prev.get("track", -1)) == int(w["track"]) else 0.0)
		last["net"] = {"queue": w["queue"], "track": w["track"], "pos": snappedf(pos, 0.1), "playing": playing}
	elif mode == Mode.RADIO and source == Source.RADIO and not station.is_empty():
		last["fm"] = {"station": {"name": str(station.get("name", "")), "url": str(station.get("url", ""))}, "playing": playing}
	elif mode == Mode.TAPE or mode == Mode.CD:
		last["media"] = {"mode": int(mode), "playing": playing}
	else:
		return
	Config.set_value("last", last)


func _exit_tree() -> void:
	# The room is being torn down: a download that returns now must not start a sound on a unit out of the tree.
	print("[Subsonic] %s: leaving the tree; a pending load is dropped" % name)
	_loading_idx = -1
	if _mode_ready and _resume.is_empty():
		_save_memory(_memory_sig)


## The base deck's scene gives the zone named MediaSlot (the CD bay's here, moved to its slot); the cassette bay's is
## made here. Both are loaded through the game's own MediaSlot (a disc rides in flat, a cassette rides in upright: its
## authored 100 x 64 x 12 mm shape is the one the bay takes), and the deck code that reads a tape's sides and place, and
## a disc's tracks, runs on whichever is in the bay of the mode that is on.
func _setup_loader() -> void:
	body_triangles = Body.build(self, get_node("Model"))
	var knob := get_node("LevelKnob") as VRKnob
	knob.value_changed.connect(set_phones_level)
	set_phones_level(knob.value)
	_build_bays()
	browser = Browser.new(self)
	for spec: Array in [["MenuButton", "menu"], ["BackButton", "back"], ["UpButton", "up"], ["DownButton", "down"],
		["NowButton", "now"]]:
		var cmd: String = spec[1]
		(get_node(str(spec[0])) as VRButton).button_pressed.connect(func() -> void:
			if _mains_gate(cmd.to_upper()):
				browser.nav(cmd))
	(get_node("ModeButton") as VRButton).button_pressed.connect(cycle_mode)
	(get_node("TapeEjectButton") as VRButton).button_pressed.connect(func() -> void:
		if _mains_gate("EJECT"):
			if _tape_door != null:
				_tape_door.press()
			else:
				_slot_tape.toggle_eject())
	(get_node("CdEjectButton") as VRButton).button_pressed.connect(func() -> void:
		if _mains_gate("EJECT"):
			_slot_cd.toggle_eject())
	_build_screen()
	print("[Subsonic] %s: body of %d triangles" % [name, body_triangles])


func _build_bays() -> void:
	# CD: the scene's own zone, put at the slot. The disc's ghost (a flat cylinder) is already under it.
	_media_slot.transform = Transform3D(Basis.IDENTITY, Vector3(Body.CD_AT.x, Body.CD_AT.y, Body.FRONT))
	_media_slot.enabled = true
	_media_slot.visible = true
	_slot_cd = MediaSlot.new()
	_slot_cd.name = "CdBay"
	_slot_cd.host = self
	_slot_cd.slot = _media_slot
	_slot_cd.insert_depth = 0.10
	add_child(_slot_cd)
	_slot_cd.inserted.connect(_on_cd_in)
	_slot_cd.removed.connect(_on_cd_out)
	# TAPE: a zone like it, for audio_cassette, with a box for a ghost.
	var zone := SnapZoneScene.instantiate() as XRToolsSnapZone
	zone.name = "TapeSlot"
	zone.grab_distance = 0.09
	zone.snap_require = "audio_cassette"
	zone.transform = Transform3D(Basis.IDENTITY, Vector3(Body.TAPE_AT.x, Body.TAPE_AT.y, Body.FRONT + 0.006))
	add_child(zone)
	var hl := Node3D.new()
	hl.name = "SnapHighlight"
	hl.set_script(SnapHighlightScript)
	zone.add_child(hl)
	var ghost := MeshInstance3D.new()
	ghost.name = "HighlightMesh"
	var gm := BoxMesh.new()
	gm.size = Vector3(0.1004, 0.0638, 0.012)
	ghost.mesh = gm
	var gmat := StandardMaterial3D.new()
	gmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	gmat.albedo_color = Color(0.2, 0.5, 1.0, 0.4)
	gmat.emission_enabled = true
	gmat.emission = Color(0.0, 0.15, 0.5)
	gmat.emission_energy_multiplier = 0.4
	ghost.material_override = gmat
	hl.add_child(ghost)
	_slot_tape = MediaSlot.new()
	_slot_tape.name = "TapeBay"
	_slot_tape.host = self
	_slot_tape.slot = zone
	_slot_tape.insert_depth = 0.09
	add_child(_slot_tape)
	_slot_tape.inserted.connect(_on_tape_in)
	_slot_tape.removed.connect(_on_tape_out)
	# The door is the base game's own: it tips out carrying the cassette (as the RETRO XR cassette deck's does).
	var tm := get_node_or_null("TapeModel") as ApplianceModel
	if tm != null and tm.has_animation("Open"):
		_tape_door = DeckDrawer.new()
		_tape_door.name = "TapeDoor"
		_tape_door.host = self
		_tape_door.model = tm
		_tape_door.slot = _slot_tape
		_tape_door.zone = zone
		_tape_door.seat_part = "TapeSeat"
		_tape_door.tag = "Subsonic"
		add_child(_tape_door)
		_tape_door.setup()
	else:
		print("[Subsonic] %s: no cassette door model: the cassette goes straight into the bay" % name)


func _build_screen() -> void:
	var vp := ViewportScene.instantiate()
	vp.name = "Screen"
	vp.screen_size = Body.SCREEN
	vp.scene = ScreenScene
	vp.viewport_size = Vector2(640, 320)
	vp.unshaded = true
	vp.update_mode = XRToolsViewport2DIn3D.UpdateMode.UPDATE_THROTTLED
	vp.throttle_fps = 12.0
	vp.position = Vector3(Body.SCREEN_AT.x, Body.SCREEN_AT.y, Body.FRONT + 0.0031)
	add_child(vp)
	_screen = vp
	_bind_screen.call_deferred(0)


## The 2D page appears a frame after the viewport does: wait for it, then hand it the browser.
func _bind_screen(attempt: int) -> void:
	if not is_instance_valid(_screen):
		return
	if not is_inside_tree():
		print("[Subsonic] %s: _bind_screen while out of the tree: given up" % name)
		return
	var sv := _screen.get_node_or_null("Viewport") as SubViewport
	if sv == null or sv.get_child_count() == 0:
		if attempt < 120:
			get_tree().create_timer(0.05).timeout.connect(_bind_screen.bind(attempt + 1))
		else:
			print("[Subsonic] %s: the screen never came up" % name)
		return
	var ui := sv.get_child(0)
	ui.call("bind", browser, self)
	browser.refresh_home()
	state_changed.connect(func() -> void:
		if browser.pages.depth() == 1:
			browser.refresh_home())
	_tick = Timer.new()
	_tick.wait_time = 1.0
	_tick.timeout.connect(func() -> void:
		if is_playing:
			state_changed.emit())
	add_child(_tick)
	_tick.start()


func _log_tag() -> String:
	return "Subsonic"


func deck_save_type() -> String:
	return "xargon.subsonic:hifi"


## The TAB menu (the spawn menu asks every object that has this).
func toggle_options_ui(camera: Node3D) -> void:
	OptionsPanel.toggle_for(self, camera)


## Library tracks are asked of the server in the file's own format (0), or transcoded to mp3 at `kbps`. It applies from
## the next queue (the cache names a track by its format).
func set_quality(kbps: int, save := true) -> void:
	transcode_kbps = maxi(kbps, 0)
	transcode_format = "mp3" if transcode_kbps > 0 else ""
	if save:
		Config.set_value("quality_kbps", transcode_kbps if transcode_kbps > 0 else null)
		print("[Subsonic] %s: quality %s" % [name, "original" if transcode_kbps == 0 else "mp3 %d kbps" % transcode_kbps])


## The VOLUME knob: the level of the unit's own speakers and of the headphones in PHONES, shown on the screen and logged.
## A lead into LINE OUT is not affected by it (as the CD player's is not): the line out is at full level and the set or
## the amplifier has the volume.
func set_phones_level(v: float) -> void:
	super.set_phones_level(v)
	if not _mode_ready:
		return              # the knob being set up with the unit, not turned
	var text := "VOLUME %d%%" % roundi(phones_level * 100.0)
	var fixed := sound_sink() != null and not _via_phones
	osd = text + (" (LINE OUT IS FIXED)" if fixed else "")
	print("[Subsonic] %s: VOLUME knob %.2f%s" % [name, phones_level,
		" (the line out stays at full level: the knob does not change it)" if fixed else ""])
	state_changed.emit()
	if is_inside_tree():
		get_tree().create_timer(1.5).timeout.connect(func() -> void:
			if osd.begins_with(text):
				osd = ""
				state_changed.emit())


## The knob's position (0..1, the percentage on the screen) as the gain it asks for. Loudness does not follow amplitude
## linearly: this is a square, so half way is a quarter of the amplitude (-12 dB), a tenth is -40 dB, and the knob
## sounds like a volume control from one end to the other.
const VOLUME_CURVE := 2.0


static func volume_gain(position: float) -> float:
	return pow(clampf(position, 0.0, 1.0), VOLUME_CURVE)


## The unit has speakers of its own. The base deck, having a line out, is silent until a lead takes its sound; this one
## plays on its built-in speakers while nothing is cabled, and a lead (LINE OUT or PHONES) takes the sound off them, as
## the base deck routes it. Which channels play is routed here; HOW LOUD is _apply_volume's.
func _apply_channel_gains() -> void:
	if _emitter == null:
		return
	var cabled := sound_sink() != null
	_emitter.set_channel_gains((1.0 if not cabled or _sink_left >= 0 else 0.0) * output_level,
		(1.0 if not cabled or _sink_right >= 0 else 0.0) * output_level)
	_apply_volume()


## The VOLUME knob is the emitter's own volume, not a channel trim: on Godot's fallback backend (the desktop) a volume set
## from anywhere (every play, every track) replaces the channel trims, which put the knob's level back to full. It sets
## the level of the built-in speakers and of the headphones in PHONES; a lead into LINE OUT is at full level (the set or
## the amplifier has the volume).
func _apply_volume() -> void:
	if _emitter == null:
		return
	var knob := 1.0 if (sound_sink() != null and not _via_phones) else volume_gain(phones_level)
	_emitter.set_volume(0.0 if _scan_dir != 0 else _volume_linear * knob)


## The cassette's reels turn with the tape's own hubs (a drawn cassette turns them from its place in the tape), as the
## cassette deck's spindles do; a cassette with no hubs has them turned at the tape's speed.
func _process(delta: float) -> void:
	super._process(delta)
	var tm := get_node_or_null("TapeModel") as ApplianceModel
	var tape := _slot_tape.get_media() if _slot_tape != null else null
	if tm == null or tape == null or not is_instance_valid(tape):
		return
	var flipped := _slot_tape.seated_side == 1
	var pairs: Array = [["ReelL", "HubTakeup"], ["ReelR", "HubSupply"]] if flipped \
		else [["ReelL", "HubSupply"], ["ReelR", "HubTakeup"]]
	for pair: Array in pairs:
		var hub := tape.find_child(pair[1], true, false) as Node3D
		for spindle in tm.parts(pair[0]):
			if hub != null:
				spindle.rotation.z = -hub.rotation.z if flipped else hub.rotation.z
			elif "tape_speed" in tape:
				spindle.rotation.z = wrapf(spindle.rotation.z + float(tape.get("tape_speed")) * 2.4 * delta, 0.0, TAU)


## The speakers stand either side of the unit: the voices are that far apart (the emitter takes half the distance).
func _setup_audio() -> void:
	super._setup_audio()
	_emitter.speaker_separation = (Body.W + Body.SPK_W) / 2.0
	print("[Subsonic] %s: built-in speakers, %.0f cm apart" % [name, (Body.W + Body.SPK_W) * 100.0])


# --- the three functions ----------------------------------------------------------------------------------

## PLAY is also OK: once the cursor has been moved with UP / DOWN it opens or plays the row it is on (there is no OK key).
## With the cursor untouched it plays and resumes as ever.
func _on_play_pressed() -> void:
	if browser != null and mains_live() and browser.has_armed_row():
		_log_event("pressed PLAY as OK")
		browser.try_activate()
		return
	super._on_play_pressed()


## REW and FF are LEFT and RIGHT on the search keyboard; everywhere else they wind, as on any deck.
func _on_rewind_pressed() -> void:
	if browser != null and mains_live() and browser.page()["kind"] == "search":
		browser.nav("left")
		return
	super._on_rewind_pressed()


func _on_ff_pressed() -> void:
	if browser != null and mains_live() and browser.page()["kind"] == "search":
		browser.nav("right")
		return
	super._on_ff_pressed()


## MODE: CD -> TAPE -> NET -> FM -> CD ...
func cycle_mode() -> void:
	if not _mains_gate("MODE"):
		return
	set_mode((int(mode) + 1) % MODE_NAMES.size())


func mode_name() -> String:
	return MODE_NAMES[mode]


## Change function. What was playing stops; the new function takes up the medium in ITS bay (a disc, a cassette) or, on
## NET, the queue it was left on and, on FM, the station. The LED of the mode on lights, the others are dark.
func set_mode(m: int, save := true) -> void:
	m = clampi(m, 0, MODE_NAMES.size() - 1)
	if _mode_ready and m == mode:
		return
	var first := not _mode_ready
	_mode_ready = true
	if not first:
		_halt()
		if mode == Mode.INTERNET:
			_net_source = source
		elif mode == Mode.RADIO:
			_fm_source = source
		_radio_wanted = false
		if _radio_timer != null:
			_radio_timer.stop()
	cover = null
	status = ""
	_snapped_media = null
	_tracks = PackedStringArray()
	_track_idx = 0
	album_path = ""
	_blank = -1.0
	mode = m as Mode
	if save:
		Config.set_value("mode", m if m != Mode.INTERNET else null)
	if mode == Mode.INTERNET:
		source = _net_source
		radio_info = {}
		if source == Source.LIBRARY:
			for song: Dictionary in queue:
				if cache != null:
					_tracks.append(cache.path(_cache_name(song)))
	elif mode == Mode.RADIO:
		# The station it was left on waits tuned: PLAY takes it up again.
		source = _fm_source
		radio_info = {}
	else:
		source = Source.MEDIA
		var slot := _slot_cd if mode == Mode.CD else _slot_tape
		if slot != null and slot.has_media():
			_media_loaded(slot.get_media())
	_update_leds()
	print("[Subsonic] %s: mode %s (%s)" % [name, MODE_NAMES[mode], "from the saved settings" if first else "pressed"])
	if browser != null:
		browser.go_home()
	state_changed.emit()


func _update_leds() -> void:
	var model := get_node_or_null("Model")
	if model == null:
		return
	for i in Body.LED_NAMES.size():
		var led := model.get_node_or_null("Led_%s" % Body.LED_NAMES[i]) as MeshInstance3D
		if led != null:
			led.material_override = Body.led_material(i, i == int(mode))


## A disc or a cassette went into its bay. On its own mode it is taken up at once; otherwise, with nothing playing, the unit
## goes to that function (as a combination set does), and with something playing it waits in the bay for MODE.
func _on_cd_in(media: Node3D) -> void:
	_bay_in(Mode.CD, media)


func _on_tape_in(media: Node3D) -> void:
	_bay_in(Mode.TAPE, media)


func _bay_in(m: int, media: Node3D) -> void:
	_log_event("%s in the %s bay: %s" % [media.name, MODE_NAMES[m], str(media.get("album_label"))])
	if mode == m:
		_media_loaded(media)
	elif _restoring:
		# Put back by the room's save: it waits in its bay; the function the unit was left on stays.
		print("[Subsonic] %s: %s came back with the room: it waits in its bay, the unit stays on %s" % [name, media.name, MODE_NAMES[mode]])
	elif not is_playing:
		set_mode(m)
	state_changed.emit()


func _on_cd_out() -> void:
	_bay_out(Mode.CD)


func _on_tape_out() -> void:
	_bay_out(Mode.TAPE)


func _bay_out(m: int) -> void:
	if mode == m and source == Source.MEDIA:
		_media_unloaded()
	state_changed.emit()


## The EJECT row of the screen: the bay of the function that is on.
func eject_current() -> void:
	var slot := _slot_cd if mode == Mode.CD else (_slot_tape if mode == Mode.TAPE else null)
	if slot != null:
		slot.toggle_eject()


## What RetroXR's `api.media_servers()` gave at registration (null on a RetroXR without it): it names a track that
## streams from a server by its title, where the file's name would be the server's id.
static var media_titles: Object = null


## The name to show for a track's path: its title when it streams from a server, else the file's name.
static func track_name(path: String) -> String:
	if media_titles != null and media_titles.has_method("track_title"):
		return str(media_titles.call("track_title", path))
	return path.get_file().get_basename()


## The names of what is on the disc or the tape in the bay of the mode that is on, in order.
func media_tracks() -> Array:
	var out: Array = []
	for path: String in _tracks:
		out.append(track_name(path))
	return out


func has_media_in_bay() -> bool:
	return source == Source.MEDIA and _snapped_media != null


func media_label() -> String:
	if _snapped_media == null:
		return ""
	var l := str(_snapped_media.get("album_label"))
	return l if l != "" else str(_snapped_media.get("album_path")).get_file()


func set_lcd_filter(on: bool) -> void:
	lcd_filter = on
	Config.set_value("lcd_filter", on)
	if _screen != null:
		var sv := _screen.get_node_or_null("Viewport") as SubViewport
		if sv != null and sv.get_child_count() > 0:
			sv.get_child(0).call("set_retro", on)
	print("[Subsonic] %s: retro LCD filter %s" % [name, "on" if on else "off"])
	state_changed.emit()


## The base deck's hooks for the media it plays: tape sides and a tape's length, a disc's tracks, saves and the net layer.
func plays_sides() -> bool:
	return mode == Mode.TAPE


func _seated_side() -> int:
	return _slot_tape.seated_side if _slot_tape != null else 0


func _side_length(a_s: float, b_s: float) -> float:
	var minutes := TapeSides.tape_minutes(a_s, b_s)
	var tape := _tape()
	if tape != null and "tape_minutes" in tape:
		tape.set("tape_minutes", minutes)
	return TapeSides.side_s(minutes)


## A cassette front-loads and plays, as on the game's own cassette deck (so it carries on when a room is loaded); a disc
## waits for PLAY. With no power it plays as soon as there is (_memory_tick).
func _autoplay_on_load() -> bool:
	if _restoring:
		# Back with the room: it plays only if it was playing when the game was closed (a cassette or a disc).
		var want := not _restore_play.is_empty() and int(_restore_play["mode"]) == int(mode) and bool(_restore_play["playing"])
		_restore_play = {}
		_log_event("restored with the room: %s" % ("it was playing, it plays" if want else "it was stopped, it waits for PLAY"))
		_tape_autoplay_pending = want
		return false if mode == Mode.CD else want
	if mode != Mode.TAPE:
		return false
	_tape_autoplay_pending = true
	return true


## The medium the room's save records for this deck: the one of the function that is on, else whichever bay holds one.
## (The game's deck entry names one medium; the other is put back in its bay by _adopt_loose_media.)
func get_snapped_media() -> Node3D:
	if _snapped_media != null:
		return _snapped_media
	for slot: MediaSlot in [_slot_tape, _slot_cd]:
		if slot != null and slot.has_media():
			return slot.get_media()
	return null


## A disc or a cassette that came back with the room and lies inside the unit without a bay holding it (the game's entry
## names one medium only): put it in its own bay.
func _adopt_loose_media() -> void:
	for pair: Array in [[_slot_cd, &"audio_disc"], [_slot_tape, &"audio_cassette"]]:
		var slot: MediaSlot = pair[0]
		if slot == null or slot.has_media():
			continue
		for node: Node in get_tree().get_nodes_in_group(pair[1]):
			var m := node as Node3D
			if m == null or not is_instance_valid(m) or m == _snapped_media or not m.is_inside_tree():
				continue
			if m.has_method("is_picked_up") and m.call("is_picked_up"):
				continue
			var local := to_local(m.global_position)
			if absf(local.x) < Body.FULL_W / 2.0 and absf(local.y) < Body.H / 2.0 and absf(local.z) < Body.D / 2.0:
				print("[Subsonic] %s: %s came back inside the unit with no bay holding it: put in the %s bay" % [name, m.name, "CD" if slot == _slot_cd else "TAPE"])
				_restoring = true
				slot.restore(m)
				_restoring = false
				break


func restore_media(media: Node3D, yaw: float = 0.0, side_out: int = 0) -> void:
	_restoring = true
	if media.is_in_group("audio_cassette"):
		_slot_tape.restore(media, 0.0, side_out)
	else:
		_slot_cd.restore(media, yaw)
	_restoring = false


func media_seat_yaw() -> float:
	return _slot_cd.seat_yaw() if mode == Mode.CD and _slot_cd != null else 0.0


func remove_media() -> void:
	eject_current()


# --- the login -----------------------------------------------------------------------------------------

func set_server(address: String) -> void:
	if Central.supported():
		print("[Subsonic] %s: the server is the game's (OPTIONS > Connectors), the address is not taken here" % name)
		return
	var norm := Api.normalize_server(address)
	if norm != client.base:
		# Another server: what the old one listed is no longer ours to show.
		Config.set_value("server_stations", null)
	Config.set_value("server", norm)
	client.configure(norm, client.user, client.token, client.salt)
	state_changed.emit()


## Sign in; the (salt, token) the server accepts is kept, the password is not. `done(ok, message)` is optional.
## One attempt at a time, and never with an empty password (a second press of the button comes with its field already
## cleared): such a press would be refused by the server and mark a login that worked as failed.
func sign_in(user: String, password: String, done: Callable = Callable()) -> void:
	if Central.supported():
		print("[Subsonic] %s: the account is the game's (OPTIONS > Connectors), nothing is signed in here" % name)
		if done.is_valid():
			done.call(is_signed_in(), "Sign in from OPTIONS > Connectors")
		return
	if _signing_in:
		print("[Subsonic] %s: a sign-in is already on its way: this press is ignored" % name)
		return
	if password.is_empty():
		print("[Subsonic] %s: sign-in without a password: %s" % [name, "ignored, already signed in" if is_signed_in() else "nothing to send"])
		if not is_signed_in():
			sign_in_error = "type the password"
			status = "SIGN IN FAILED"
			state_changed.emit()
		if done.is_valid():
			done.call(is_signed_in(), "" if is_signed_in() else "type the password")
		return
	_signing_in = true
	var was_signed_in := is_signed_in()
	status = "SIGNING IN"
	sign_in_error = ""
	state_changed.emit()
	var h := {}
	h["ok"] = func(u: String, a_salt: String, a_token: String) -> void:
		_signing_in = false
		client.sign_in_failed.disconnect(h["fail"])
		Config.set_value("user", u)
		Config.set_value("salt", a_salt)
		Config.set_value("token", a_token)
		status = ""
		state_changed.emit()
		refresh_server_stations()
		if done.is_valid():
			done.call(true, "")
	h["fail"] = func(msg: String) -> void:
		_signing_in = false
		client.signed_in.disconnect(h["ok"])
		sign_in_error = msg
		# A login that worked before still works: the refusal is of this attempt only.
		status = "" if was_signed_in else "SIGN IN FAILED"
		state_changed.emit()
		if done.is_valid():
			done.call(false, msg)
	client.signed_in.connect(h["ok"], CONNECT_ONE_SHOT)
	client.sign_in_failed.connect(h["fail"], CONNECT_ONE_SHOT)
	client.sign_in(user, password)


func sign_out() -> void:
	if Central.supported():
		return
	stop()
	Config.forget_login()
	client.configure(client.base, client.user, "", "")
	state_changed.emit()


func is_signed_in() -> bool:
	return client.has_login()


# --- radio stations: the player's own, merged with the server's -------------------------------------------

## Every station on offer: the player's own first, then the ones the server keeps (Radio.merge). Rows are
## {name, url, source}, source "user" or "server".
func stations() -> Array:
	var s := Config.load_all()
	return Radio.merge(s["server_stations"], s["stations"])


## Ask the server for its stations and keep them (settings, so they show at once next time and without a network).
## `done` is called with the merged list when the answer is in; a failure keeps what was kept and logs it.
func refresh_server_stations(done: Callable = Callable()) -> void:
	if not client.has_login():
		if done.is_valid():
			done.call(stations())
		return
	client.call_api(Api.get_radio_stations(), func(ok: bool, data: Variant, _code: int) -> void:
		if ok:
			var rows := Api.radio_stations(data)
			Config.set_value("server_stations", rows if not rows.is_empty() else null)
			print("[Subsonic] %s: the server lists %d radio station(s)" % [name, rows.size()])
			state_changed.emit()
		else:
			print("[Subsonic] %s: could not read the server's radio stations (%s)" % [name, str(data)])
		if done.is_valid():
			done.call(stations()))


# --- the queue -----------------------------------------------------------------------------------------

## Play `songs` (rows from Api.album_songs / search / playlist) from index `start`.
func play_songs(songs: Array, start: int = 0) -> void:
	if songs.is_empty():
		print("[Subsonic] %s: nothing to play" % name)
		return
	if mode != Mode.INTERNET:
		set_mode(Mode.INTERNET)
	_halt()
	source = Source.LIBRARY
	queue = songs.duplicate()
	station = {}
	radio_info = {}
	_radio_wanted = false
	_radio_timer.stop()
	_tracks = PackedStringArray()
	for song: Dictionary in queue:
		_tracks.append(cache.path(_cache_name(song)))
	_track_idx = clampi(start, 0, queue.size() - 1)
	_played = {}
	print("[Subsonic] %s: queue of %d, starting at %d" % [name, queue.size(), _track_idx + 1])
	state_changed.emit()
	play()


## Play a station ({name, url}). A playlist address is read first and the first stream in it played.
func play_station(st: Dictionary) -> void:
	if st.is_empty() or str(st.get("url", "")).is_empty():
		return
	if mode != Mode.RADIO:
		set_mode(Mode.RADIO)
	_halt()
	source = Source.RADIO
	station = st
	queue = []
	radio_info = {}
	_radio_retries = 0
	_radio_wanted = true
	_track_idx = 0
	_tracks = PackedStringArray()
	status = "LOADING"
	print("[Subsonic] %s: tuning to %s" % [name, st.get("name", "?")])
	state_changed.emit()
	var url := str(st["url"])
	if Radio.is_azuracast_page(url):
		# A public player page is HTML: the stream is the one its now-playing API names.
		client.get_json(Radio.azuracast_nowplaying_url(url), func(ok: bool, data: Variant, _code: int) -> void:
			if not _radio_wanted or station != st:
				return
			var info := Radio.parse_azuracast(data) if ok else {}
			if info.is_empty() or str(info["listen_url"]).is_empty():
				print("[Subsonic] %s: %s is a station page but names no stream" % [name, url])
				status = "NO STREAM"
				state_changed.emit()
				return
			radio_info = info
			_radio_info_msec = Time.get_ticks_msec()
			_load_radio_art(str(info.get("art", "")))
			print("[Subsonic] %s: %s is an AzuraCast page, its stream is %s" % [name, url, info["listen_url"]])
			_start_radio(str(info["listen_url"]))
			state_changed.emit())
	elif Radio.is_playlist_url(url):
		client.get_text(url, func(ok: bool, text: Variant, _code: int) -> void:
			if not _radio_wanted or station != st:
				return
			var found := PackedStringArray()
			if ok:
				found = Radio.parse_pls(str(text)) if url.get_slice("?", 0).to_lower().ends_with(".pls") else Radio.parse_m3u(str(text), url)
			if found.is_empty():
				print("[Subsonic] %s: no stream in the playlist %s" % [name, url])
				status = "NO STREAM"
				state_changed.emit()
				return
			_start_radio(found[0]))
	else:
		_start_radio(url)
	_poll_radio()
	_radio_timer.start()


func _start_radio(stream_url: String) -> void:
	_tracks = PackedStringArray([stream_url])
	_track_idx = 0
	status = ""
	play()


func _cache_name(song: Dictionary) -> String:
	return Api.cache_name(song, transcode_format)


## The song at a queue index, or {}.
func song_at(idx: int) -> Dictionary:
	return queue[idx] if source == Source.LIBRARY and idx >= 0 and idx < queue.size() else {}


# --- playing -------------------------------------------------------------------------------------------

## Every path to a sound goes through here. A library track not in the cache is fetched first.
func play() -> void:
	if not is_inside_tree():
		# A download or a retry that returns after the room was left: a sound needs the tree (RetroXR would fail here).
		print("[Subsonic] %s: play() while out of the tree: nothing started" % name)
		return
	if source == Source.NONE:
		_log_event("PLAY with nothing chosen: pick something on the screen")
		return
	if source == Source.MEDIA:
		if _snapped_media == null:
			status = "NO DISC" if mode == Mode.CD else "NO TAPE"
			_log_event("PLAY: the %s bay is empty" % MODE_NAMES[mode])
			state_changed.emit()
			return
		status = ""
		super.play()
		state_changed.emit()
		return
	if source == Source.RADIO and _tracks.is_empty() and not station.is_empty():
		# Back on NET with a station tuned before: tune it again (its stream address was not kept).
		play_station(station)
		return
	if source == Source.LIBRARY and _track_idx >= 0 and _track_idx < queue.size():
		var song: Dictionary = queue[_track_idx]
		var cname := _cache_name(song)
		if not cache.has(cname):
			# Not in the cache: play it AS IT COMES (libVLC opens the stream; a slow server is heard after a second
			# instead of after the whole file), and fill the cache behind it for next time.
			if _stream_now(song):
				return
			_fetch(_track_idx, true)
			return
		_stream_started_msec = 0
		cache.touch(cname)
		_prefetch(_track_idx + 1)
		_load_cover(str(song.get("cover", "")))
	_loading_idx = -1
	if status == "LOADING":
		status = ""
	super.play()
	state_changed.emit()


## The OK key on the Now playing page: pause what is on, or carry on.
func toggle_pause() -> void:
	if is_playing and not _paused:
		_on_pause_pressed()
	else:
		_on_play_pressed()


## The base stop() / track-end flush the audio emitter (stop, play, get_stream_playback on a player RetroXR has already
## taken out of the tree: the three errors of the room change). Out of the tree only the state is let go.
func _stop_out_of_tree(who: String) -> void:
	print("[Subsonic] %s: %s while out of the tree: libVLC stopped, emitter not flushed" % [name, who])
	if _vlc != null:
		_vlc.stop()
	is_playing = false
	_paused = false


func stop() -> void:
	if not is_inside_tree():
		_stop_out_of_tree("stop()")
		return
	_tape_autoplay_pending = false
	_loading_idx = -1
	if source == Source.RADIO:
		_radio_wanted = false
	if status == "LOADING":
		status = ""
	super.stop()
	state_changed.emit()


## Stop what is on without forgetting the queue's identity (a new source is about to replace it).
func _halt() -> void:
	_loading_idx = -1
	cover = null
	if is_playing:
		if not is_inside_tree():
			_stop_out_of_tree("_halt()")
			return
		super.stop()


## Start the track from the server's stream. This is the base play()'s open-and-go, with the stream address (which
## carries the login) opened but never logged. False if libVLC could not be started on it.
func _stream_now(song: Dictionary) -> bool:
	if not _mains_gate("play") or _vlc == null:
		return false
	var url: String = client.url_for(Api.stream(str(song["id"]), transcode_format, transcode_kbps))
	if not _vlc.open(url, false):
		print("[Subsonic] %s: libVLC would not open the stream of '%s'" % [name, song.get("title", "?")])
		return false
	_stream_started_msec = Time.get_ticks_msec()
	_log_event("streaming track %d of %d: '%s' (not in the cache yet)" % [_track_idx + 1, queue.size(), song.get("title", "?")])
	_vlc.play()
	_vlc.set_volume(100)
	is_playing = true
	_paused = false
	_scan_dir = 0
	_loading_idx = -1
	status = ""
	if _emitter:
		_emitter.flush()
		_apply_volume()
	_update_status()
	_load_cover(str(song.get("cover", "")))
	# The cache is filled once the stream has had the server to itself for a moment, then the next track is fetched.
	var idx := _track_idx
	var q := queue
	if is_inside_tree():
		get_tree().create_timer(2.5).timeout.connect(func() -> void:
			if q == queue and idx < queue.size():
				_fetch(idx, false)
				_prefetch(idx + 1))
	else:
		print("[Subsonic] %s: out of the tree: the cache fill after the stream is skipped" % name)
	state_changed.emit()
	return true


func _fetch(idx: int, then_play: bool) -> void:
	var song: Dictionary = queue[idx]
	var cname := _cache_name(song)
	if then_play:
		_loading_idx = idx
		status = "LOADING"
		state_changed.emit()
	if _downloading.has(cname):
		return
	_downloading[cname] = true
	print("[Subsonic] %s: fetching '%s' (%s)" % [name, song.get("title", "?"), cname])
	var call := Api.stream(str(song["id"]), transcode_format, transcode_kbps)
	var queue_ref := queue
	client.download(call, cache.part_path(cname), func(ok: bool, _data: Variant, code: int) -> void:
		_downloading.erase(cname)
		if ok and cache.commit(cname):
			var protect: Array = [cname, _cache_name(queue_ref[mini(idx + 1, queue_ref.size() - 1)])]
			cache.trim(protect)
			if then_play and _loading_idx == idx and queue_ref == queue and _track_idx == idx:
				play()
			return
		print("[Subsonic] %s: could not fetch '%s' (code %d)" % [name, song.get("title", "?"), code])
		if then_play and _loading_idx == idx:
			_loading_idx = -1
			status = "NO LINK" if code == 0 else "ERROR"
			state_changed.emit())


func _prefetch(idx: int) -> void:
	if idx < queue.size() and not cache.has(_cache_name(queue[idx])):
		_fetch(idx, false)


## The cover of what plays: asked of the server once per cover (kept in memory, 24 at most), 192 px.
func _load_cover(id: String) -> void:
	cover = null
	if id.is_empty() or not client.has_login():
		return
	if _covers.has(id):
		cover = _covers[id]
		return
	client.fetch_bytes(Api.cover_art(id, 192), func(ok: bool, bytes: Variant, _code: int) -> void:
		if not ok:
			return
		var tex := _texture_from(bytes as PackedByteArray)
		if tex == null:
			return
		if _covers.size() >= 24:
			_covers.erase(_covers.keys()[0])
		_covers[id] = tex
		if source == Source.LIBRARY and str(song_at(_track_idx).get("cover", "")) == id:
			cover = tex
			state_changed.emit())


## The picture a station's now-playing names (AzuraCast: the song's art). One fetch per address.
func _load_radio_art(url: String) -> void:
	if url == _radio_art_url:
		return
	_radio_art_url = url
	cover = null
	if url.is_empty() or not (url.begins_with("http://") or url.begins_with("https://")):
		return
	if _covers.has(url):
		cover = _covers[url]
		return
	client.get_bytes(url, func(ok: bool, bytes: Variant, _code: int) -> void:
		if not ok or url != _radio_art_url or source != Source.RADIO:
			return
		var tex := _texture_from(bytes as PackedByteArray)
		if tex == null:
			return
		if _covers.size() >= 24:
			_covers.erase(_covers.keys()[0])
		_covers[url] = tex
		cover = tex
		state_changed.emit())


func _texture_from(data: PackedByteArray) -> Texture2D:
	var img := Image.new()
	if img.load_jpg_from_buffer(data) != OK and img.load_png_from_buffer(data) != OK and img.load_webp_from_buffer(data) != OK:
		print("[Subsonic] %s: a picture that is no image I know (%d bytes)" % [name, data.size()])
		return null
	return ImageTexture.create_from_image(img)


## The cache's size changed in the TAB menu (or its contents should be looked at).
func apply_cache_size() -> void:
	cache.set_cap(Config.cache_bytes())
	cache.trim(_protected())
	state_changed.emit()


func clear_cache() -> void:
	cache.clear(_protected())
	state_changed.emit()


func _protected() -> Array:
	var keep: Array = []
	if source == Source.LIBRARY:
		for i in [_track_idx, _track_idx + 1]:
			if i >= 0 and i < queue.size():
				keep.append(_cache_name(queue[i]))
	return keep


# --- the base deck's questions --------------------------------------------------------------------------

func has_track_skip() -> bool:
	return source == Source.LIBRARY or (source == Source.MEDIA and mode == Mode.CD)


## A library track scans (it is a file), and so does a disc or a tape (the base deck's FF and REW); a station does not.
func has_scan() -> bool:
	return source == Source.LIBRARY or source == Source.MEDIA


## How many tracks the queue, the disc or the tape has.
func _count() -> int:
	return queue.size() if source == Source.LIBRARY else _tracks.size()


## What plays when the track ends: the same track (REPEAT ONE), a random one not yet played (SHUFFLE; REPEAT ALL
## starts a new round), the next (REPEAT ALL wraps) or nothing (-1). A station never ends: a dropped stream is retried.
func _track_after(idx: int) -> int:
	if source == Source.MEDIA and mode == Mode.TAPE:
		return super._track_after(idx)             # a tape runs on through its tracks and stops at the side's end
	if (source != Source.LIBRARY and source != Source.MEDIA) or _count() == 0:
		return -1
	if repeat == 2:
		return idx
	return _pick_next(idx, repeat == 1)


func _pick_next(idx: int, wrap: bool) -> int:
	if shuffle:
		_played[idx] = true
		var left: Array = []
		var n := _count()
		for i in n:
			if not _played.has(i) and i != idx:
				left.append(i)
		if left.is_empty():
			if not wrap or n < 2:
				return -1
			_played = {idx: true}
			for i in n:
				if i != idx:
					left.append(i)
		return int(left[_rng.randi_range(0, left.size() - 1)])
	if idx + 1 < _count():
		return idx + 1
	return 0 if wrap else -1


## NEXT on the unit or the screen: the next track by the same rule, and past the end of a queue only with REPEAT ALL.
func _on_next_pressed() -> void:
	if not _mains_gate("NEXT"):
		return
	_log_event("pressed NEXT")
	if not has_track_skip():
		return
	var n := _pick_next(_track_idx, repeat == 1)
	if n >= 0:
		_goto_track(n)


func set_shuffle(on: bool) -> void:
	shuffle = on
	_played = {}
	Config.set_value("shuffle", on if on else null)
	print("[Subsonic] %s: shuffle %s" % [name, "on" if on else "off"])
	state_changed.emit()


## off -> all -> one -> off
func cycle_repeat() -> void:
	repeat = (repeat + 1) % 3
	Config.set_value("repeat", repeat if repeat > 0 else null)
	print("[Subsonic] %s: repeat %s" % [name, REPEAT_NAMES[repeat]])
	state_changed.emit()


## Jump to a fraction (0..1) of the track playing. A station has nothing to seek in.
func seek_to(fraction: float) -> void:
	if source != Source.LIBRARY or not is_playing or _vlc == null:
		return
	_vlc.set_position(clampf(fraction, 0.0, 1.0))
	state_changed.emit()


func _rebuild_tracks() -> void:
	# On NET the queue is the album: there is no folder to read. A disc or a tape is read as the base deck reads it.
	if source == Source.MEDIA:
		super._rebuild_tracks()


## libVLC could not open or keep a stream. A station is retried like a dropped one; a library stream is NO LINK.
func _on_vlc_error() -> void:
	if not is_playing:
		return
	if source == Source.RADIO:
		_on_track_finished()
		return
	if source == Source.LIBRARY and _stream_started_msec > 0:
		_stream_started_msec = 0
		is_playing = false
		_paused = false
		status = "NO LINK"
		print("[Subsonic] %s: libVLC could not play the stream of '%s'" % [name, song_at(_track_idx).get("title", "?")])
		_update_status()
		state_changed.emit()


func _on_track_finished() -> void:
	if not is_inside_tree():
		# libVLC reports an end while the room is torn down: the base handler would advance or flush the emitter.
		_stop_out_of_tree("track end")
		return
	if source == Source.RADIO and _radio_wanted and not NetworkManager.is_client():
		# A radio does not end: the stream dropped. Try again a few times, then say so.
		is_playing = false
		_radio_retries += 1
		if _radio_retries > RADIO_RETRIES:
			print("[Subsonic] %s: %s dropped %d times, giving up" % [name, station.get("name", "?"), RADIO_RETRIES])
			_radio_wanted = false
			status = "NO LINK"
			state_changed.emit()
			return
		print("[Subsonic] %s: %s dropped, retrying (%d of %d)" % [name, station.get("name", "?"), _radio_retries, RADIO_RETRIES])
		status = "LOADING"
		state_changed.emit()
		if is_inside_tree():
			get_tree().create_timer(RADIO_RETRY_SECONDS).timeout.connect(func() -> void:
				if _radio_wanted and source == Source.RADIO:
					play())
		else:
			print("[Subsonic] %s: out of the tree: the radio retry is not scheduled" % name)
			status = ""
		return
	if _stream_started_msec > 0 and source == Source.LIBRARY and Time.get_ticks_msec() - _stream_started_msec < 6000 \
			and _vlc_time_sec() < 1.0:
		# The stream ended before it began: the server did not answer (or refused). Say so; do not run on to the next track.
		_stream_started_msec = 0
		is_playing = false
		_paused = false
		status = "NO LINK"
		print("[Subsonic] %s: the stream of '%s' did not start" % [name, song_at(_track_idx).get("title", "?")])
		_update_status()
		state_changed.emit()
		return
	super._on_track_finished()
	state_changed.emit()


# --- radio now-playing ---------------------------------------------------------------------------------

func _poll_radio() -> void:
	if source != Source.RADIO or not _radio_wanted:
		_radio_timer.stop()
		return
	var api_url := Radio.azuracast_nowplaying_url(str(station.get("url", "")))
	if api_url.is_empty() and not _tracks.is_empty():
		api_url = Radio.azuracast_nowplaying_url(_tracks[0])
	if api_url.is_empty():
		return
	var asked := station
	client.get_json(api_url, func(ok: bool, data: Variant, _code: int) -> void:
		if not ok or station != asked:
			return
		var info := Radio.parse_azuracast(data)
		if info != radio_info:
			radio_info = info
			_radio_info_msec = Time.get_ticks_msec()
			_load_radio_art(str(info.get("art", "")))
			state_changed.emit())


# --- what other mods may ask ---------------------------------------------------------------------------

## {} when nothing is on. For another mod and for the screen: title / artist / album, `position` and `length` in
## seconds (0 for a station), `source` ("library" | "radio"), and for the screen `paused`, `index` / `count` in the
## queue, `format` ("FLAC 1000 kbps"), `next` (what comes next), `shuffle`, `repeat`.
func now_playing() -> Dictionary:
	# A tape deck always has its counter to show, playing or not: the page is TAPE's home.
	if mode == Mode.TAPE and source == Source.MEDIA:
		return _media_now_playing()
	if not is_playing:
		return {}
	if source == Source.RADIO:
		var np := radio_info
		return {"source": "radio", "station": str(station.get("name", "")), "title": str(np.get("title", "")),
			"artist": str(np.get("artist", "")), "album": str(np.get("album", "")), "position": _radio_position(np),
			"length": float(np.get("duration", 0)), "paused": is_paused(), "index": 0, "count": 0, "format": "",
			"next": str(np.get("next_title", "")), "shuffle": false, "repeat": 0}
	if source == Source.MEDIA:
		return _media_now_playing()
	var song := song_at(_track_idx)
	var fmt := str(song.get("suffix", "")).to_upper()
	if int(song.get("bitrate", 0)) > 0:
		fmt += (" " if not fmt.is_empty() else "") + "%d kbps" % int(song["bitrate"])
	var after := _pick_preview()
	return {"source": "library", "title": str(song.get("title", "")), "artist": str(song.get("artist", "")),
		"album": str(song.get("album", "")), "position": _vlc_time_sec(), "length": float(song.get("duration", 0)),
		"paused": is_paused(), "index": _track_idx, "count": queue.size(), "format": fmt,
		"next": str(song_at(after).get("title", "")) if after >= 0 else "", "shuffle": shuffle, "repeat": repeat}


## What the screen is told while a disc or a tape plays.
func _media_now_playing() -> Dictionary:
	var title := ""
	if _blank >= 0.0:
		title = "(blank tape)"
	elif _track_idx >= 0 and _track_idx < _tracks.size():
		title = track_name(_tracks[_track_idx])
	var fmt := "CD" if mode == Mode.CD else "TAPE  SIDE %s" % TapeSides.side_name(_side)
	var after := _pick_preview() if mode == Mode.CD else (_track_idx + 1 if _track_idx + 1 < _tracks.size() else -1)
	# A tape's counter is the time run on the side (what is written on the cassette), playing or stopped.
	var pos := _vlc_time_sec()
	var tape := _tape()
	if mode == Mode.TAPE and tape != null and _laid_out():
		pos = _tape_side_time(tape)
	return {"source": "media", "tape": mode == Mode.TAPE, "side": TapeSides.side_name(_side), "title": title, "artist": "", "album": media_label(), "position": pos,
		"loaded": has_media_in_bay(), "stopped": not is_playing,
		"length": _vlc_length_sec(), "paused": is_paused(), "index": _track_idx, "count": _tracks.size(), "format": fmt,
		"next": track_name(_tracks[after]) if after >= 0 and after < _tracks.size() else "",
		"shuffle": shuffle if mode == Mode.CD else false, "repeat": repeat if mode == Mode.CD else 0}


## How far into the song on air: what AzuraCast said at the last poll, run on by the time since (it is asked every 10 s).
func _radio_position(np: Dictionary) -> float:
	var at := float(np.get("elapsed", 0)) + (Time.get_ticks_msec() - _radio_info_msec) / 1000.0
	var dur := float(np.get("duration", 0))
	return minf(at, dur) if dur > 0.0 else at


## What would play after this track if nothing changed, for "next" on the screen (a shuffle is not previewed).
func _pick_preview() -> int:
	if shuffle:
		return -1
	if repeat == 2:
		return _track_idx
	if _track_idx + 1 < _count():
		return _track_idx + 1
	return 0 if repeat == 1 and _count() > 1 else -1