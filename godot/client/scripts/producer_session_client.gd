extends RefCounted
## Transport identity only; inner CAN telemetry/control layouts stay unchanged.

const MAGIC := 0x31535443 # CTS1
const VERSION := 1
const CAPABILITY_FLAG := 0x08
const KIND_DATA := 1
const KIND_KEEPALIVE := 2
const KIND_RELEASE := 3
const RETRY_MS := 500
const TIMEOUT_MS := 2500

var producer := Crypto.new().generate_random_bytes(16).hex_encode()
var nonce := ""
var token := PackedByteArray()
var mode := "unknown"
var capability_seen := false
var _challenge := ""
var _next_send_ms := 0
var _last_reply_ms := -1


func observe_capability(supported: bool) -> void:
	if supported:
		if not capability_seen:
			capability_seen = true
			restart()
	elif not capability_seen:
		mode = "legacy"


func restart() -> void:
	token = PackedByteArray()
	nonce = Crypto.new().generate_random_bytes(16).hex_encode()
	_challenge = ""
	mode = "registering" if capability_seen else "unknown"
	_next_send_ms = 0
	_last_reply_ms = -1


func ready() -> bool:
	return mode in ["legacy", "scoped"]


func next_packet(now_ms: int) -> PackedByteArray:
	if mode == "scoped" and now_ms - _last_reply_ms > TIMEOUT_MS:
		restart()
	if now_ms < _next_send_ms:
		return PackedByteArray()
	_next_send_ms = now_ms + RETRY_MS
	if mode == "scoped":
		return envelope(PackedByteArray(), KIND_KEEPALIVE)
	if mode == "registering":
		var message := {"type": "gateway_producer", "version": VERSION,
			"action": "hello" if _challenge.is_empty() else "confirm",
			"producer": producer, "nonce": nonce}
		if not _challenge.is_empty():
			message["challenge"] = _challenge
			# Retry hello if a challenge/ready was lost beyond the server window.
			_challenge = ""
		return JSON.stringify(message).to_utf8_buffer()
	return PackedByteArray()


func receive_registration(packet: PackedByteArray, now_ms: int) -> bool:
	if mode != "registering" or packet.size() > 1024:
		return false
	var text := packet.get_string_from_utf8()
	if text.to_utf8_buffer() != packet:
		return false
	var message: Variant = JSON.parse_string(text)
	if not message is Dictionary or message.get("type") != "gateway_producer" \
			or message.get("version") != VERSION or message.get("producer") != producer \
			or message.get("nonce") != nonce:
		return false
	if message.get("action") == "challenge" and _valid_hex(message.get("challenge")):
		_challenge = message.challenge
		_next_send_ms = now_ms
	elif message.get("action") == "ready" and _valid_hex(message.get("token")):
		token = String(message.token).hex_decode()
		mode = "scoped"
		_last_reply_ms = now_ms
		_next_send_ms = now_ms
		return true
	return false


func envelope(payload: PackedByteArray, kind: int = KIND_DATA) -> PackedByteArray:
	if mode != "scoped" or token.size() != 16:
		return PackedByteArray()
	var packet := PackedByteArray()
	packet.resize(24)
	packet.encode_u32(0, MAGIC)
	packet[4] = VERSION
	packet[5] = kind
	for index in 16:
		packet[8 + index] = token[index]
	packet.append_array(payload)
	return packet


func unwrap(packet: PackedByteArray) -> PackedByteArray:
	if mode != "scoped" or packet.size() <= 24 or packet.decode_u32(0) != MAGIC \
			or packet[4] != VERSION or packet[5] != KIND_DATA \
			or packet.decode_u16(6) != 0 or packet.slice(8, 24) != token:
		return PackedByteArray()
	return packet.slice(24)


func note_heartbeat(now_ms: int) -> void:
	_last_reply_ms = now_ms


static func _valid_hex(value: Variant) -> bool:
	if not value is String or value.length() != 32 or value == "0".repeat(32):
		return false
	for character in value:
		if character not in "0123456789abcdef":
			return false
	return true
