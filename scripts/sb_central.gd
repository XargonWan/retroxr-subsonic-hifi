## The game's own Subsonic / Navidrome connection (OPTIONS > Connectors), when this RetroXR has one.
##
## A RetroXR that exposes `api.media_servers()` signs in once for every object that wants the server: the Hi-Fi then
## asks IT for each call (it makes it as the player; the salt and token never reach this mod) and shows no
## server or sign-in of its own. An older RetroXR has no such method: `ms` stays null and the Hi-Fi keeps the sign-in
## it always had (sb_client.gd, hifi_options_2d.gd).
##
## `ms` is set once, from mod_main.gd's register(). A static var outlives the objects, which are built later.
extends RefCounted

const KIND := "subsonic"

static var ms: Object = null


## This RetroXR has global connectors (whether or not the player has set Subsonic up in them).
static func supported() -> bool:
	return ms != null


## The player has set Subsonic up in OPTIONS > Connectors and left it on.
static func available() -> bool:
	return ms != null and bool(ms.call("is_configured", KIND))


static func adopt(api: Object) -> void:
	if api != null and api.has_method("media_servers"):
		ms = api.call("media_servers")
		print("[Subsonic] this RetroXR has global connectors: the Hi-Fi uses OPTIONS > Connectors")
	else:
		ms = null
		print("[Subsonic] this RetroXR has no global connectors: the Hi-Fi keeps its own sign-in")


static func server_url() -> String:
	return str(ms.call("server_url", KIND)) if ms != null else ""


static func user_name() -> String:
	return str((ms.call("account", KIND) as Dictionary).get("user", "")) if ms != null else ""


## [endpoint, pairs] (sb_api's shape) -> the endpoint and a parameter Dictionary, as the game's connection takes them.
static func params_of(call: Array) -> Dictionary:
	var d := {}
	for p: Variant in call[1]:
		d[str((p as Array)[0])] = (p as Array)[1]
	return d
