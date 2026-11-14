## Moves bytes between ONE TCP client and the game. It knows nothing about
## the protocol's meaning (that is ai_protocol.gd); it only splits the
## incoming stream into lines and sends reply lines back.
extends RefCounted

const MAX_LINE_BYTES := 65536

var tcp := TCPServer.new()
var peer: StreamPeerTCP = null
var buffer := PackedByteArray()
var listening := false
var client_address := ""


func start(bind_address: String, port: int) -> Error:
	stop()
	var err := tcp.listen(port, bind_address)
	listening = err == OK
	return err


func stop() -> void:
	drop_client()
	if listening:
		tcp.stop()
	listening = false


func has_client() -> bool:
	return peer != null


func drop_client() -> void:
	if peer != null:
		peer.disconnect_from_host()
	peer = null
	buffer.clear()
	client_address = ""


## Call every frame. Accepts a new client, refuses extra ones, and notices
## when the client went away. Returns the events that happened, in order:
## "disconnected" and/or "connected".
func poll_connection() -> Array[String]:
	var events: Array[String] = []
	if peer != null:
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			drop_client()
			events.append("disconnected")
	while listening and tcp.is_connection_available():
		var incoming := tcp.take_connection()
		if peer == null:
			peer = incoming
			peer.set_no_delay(true)     # send small replies immediately
			buffer.clear()
			client_address = "%s:%d" % [peer.get_connected_host(), peer.get_connected_port()]
			events.append("connected")
		else:
			# Only one client at a time: tell the newcomer and hang up.
			incoming.put_data('{"error":"server busy: another client is connected"}\n'.to_utf8_buffer())
			incoming.disconnect_from_host()
	return events


## Returns the next complete line (without "\n"), or null if none has arrived
## yet. A line that is far too long is returned as "" so it gets an error reply.
func read_line():
	if peer == null:
		return null
	var idx := buffer.find(10)
	if idx < 0:
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			return null
		var available := peer.get_available_bytes()
		if available > 0:
			var res: Array = peer.get_partial_data(available)
			if res[0] == OK:
				buffer.append_array(res[1])
		idx = buffer.find(10)
		if idx < 0:
			if buffer.size() > MAX_LINE_BYTES:
				buffer.clear()
				return ""
			return null
	var line := buffer.slice(0, idx).get_string_from_utf8().strip_edges()
	buffer = buffer.slice(idx + 1)
	return line


func send_line(text: String) -> void:
	if peer != null:
		peer.put_data((text + "\n").to_utf8_buffer())
