// Engine/src/Extensions/BF_Editor_Level/Shared_Session.odin
//
// Shared authoring session for the active `.blevel` sidecar. The host opens a
// BF_REP dedicated-server session and the guest connects as a client; both use
// the replication RPC channel to trade chunked document snapshots in memory.
// Session start/stop is deferred between frames, snapshot application happens
// in the level UI step, and the RPC handler only queues completed transfers.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import Core "../../Core"
import CoreEditor "../../Core/Editor"

@(private)
SHARED_SESSION_RPC_ID :: u32(0x5348_5331)
@(private)
SHARED_SESSION_MSG_HELLO :: u8(1)
@(private)
SHARED_SESSION_MSG_SNAPSHOT :: u8(2)
@(private)
SHARED_SESSION_HEADER_SIZE :: 25
@(private)
SHARED_SESSION_CHUNK_DATA_MAX :: 48 * 1024
@(private)
SHARED_SESSION_MAX_SNAPSHOT :: 64 * 1024 * 1024
@(private)
SHARED_SESSION_MAX_PEERS :: 8
@(private)
SHARED_SESSION_DEBOUNCE_MS :: u64(120)
@(private)
SHARED_SESSION_DEFAULT_PORT :: u16(14544)
@(private)
SHARED_SESSION_MAX_PLAYERS :: u32(8)
@(private)
SHARED_SESSION_MAX_PENDING_SNAPSHOTS :: 4

@(private)
SHARED_SESSION_ROLE :: enum u8 {
	Offline,
	Host,
	Client,
}

@(private)
SHARED_SESSION_OP :: enum u8 {
	None,
	Host,
	Join,
	Stop,
}

@(private)
Shared_Session_Reassembly :: struct {
	peer:        u32,
	active:      bool,
	transfer_id: u64,
	hash:        u64,
	total:       u32,
	received:    u32,
	buffer:      [dynamic]u8,
}

@(private)
Shared_Session_Pending_Snapshot :: struct {
	sender: u32,
	hash:   u64,
	data:   []u8,
}

@(private)
SHARED_SESSION :: struct {
	allocator: mem.Allocator,
	mutex:     sync.Mutex,

	role:       SHARED_SESSION_ROLE,
	error_buf:  [CoreEditor.SHARED_SESSION_ERROR_MAX]u8,
	error_len:  u32,
	remote_host: [128]u8,
	remote_host_len: u32,
	remote_port: u16,

	pending_op:   SHARED_SESSION_OP,
	pending_host: string,
	pending_port: u16,
	config_host:    string,
	config_map_key: string,

	reassembly:       [SHARED_SESSION_MAX_PEERS]Shared_Session_Reassembly,
	pending_snapshots: [dynamic]Shared_Session_Pending_Snapshot,
	last_sent_hash:   u64,
	last_applied_hash: u64,
	has_sent:         bool,
	has_applied:      bool,
	has_synced:       bool,
	last_seen_revision: u64,
	suppress_active:  bool,
	suppress_revision: u64,
	dirty_since_ms:   u64,
	has_dirty:        bool,
	force_send:       bool,
	last_client_count: u32,
	hello_sent:       bool,
	next_transfer_id: u64,
	bytes_sent:       u64,
	bytes_received:   u64,
	snapshots_sent:   u64,
	snapshots_applied: u64,
	auto_checked:     bool,
}

@(private)
SHARED_SESSION_VALUE: SHARED_SESSION

@(private)
shared_session_ensure_locked :: proc(st: ^SHARED_SESSION) {
	if st.allocator.procedure == nil do st.allocator = EXT.allocator
	if st.pending_snapshots == nil {
		st.pending_snapshots = make([dynamic]Shared_Session_Pending_Snapshot, 0, 4, st.allocator)
	}
}

@(private)
shared_session_free_config_locked :: proc(st: ^SHARED_SESSION) {
	if len(st.config_host) > 0 do delete(st.config_host, st.allocator)
	if len(st.config_map_key) > 0 do delete(st.config_map_key, st.allocator)
	st.config_host = ""
	st.config_map_key = ""
}

@(private)
shared_session_set_config_locked :: proc(st: ^SHARED_SESSION, host, map_key: string) {
	shared_session_free_config_locked(st)
	st.config_host = strings.clone(host, st.allocator)
	st.config_map_key = strings.clone(map_key, st.allocator)
}

@(private)
shared_session_init :: proc(allocator: mem.Allocator) {
	st := &SHARED_SESSION_VALUE
	st.allocator = allocator
	st.pending_snapshots = make([dynamic]Shared_Session_Pending_Snapshot, 0, 4, allocator)
}

@(private)
shared_session_now_ms :: proc() -> u64 {
	return u64(time.tick_now()._nsec / 1_000_000)
}

@(private)
shared_session_put_u32 :: proc(dst: []u8, offset: int, value: u32) {
	dst[offset + 0] = u8(value)
	dst[offset + 1] = u8(value >> 8)
	dst[offset + 2] = u8(value >> 16)
	dst[offset + 3] = u8(value >> 24)
}

@(private)
shared_session_put_u64 :: proc(dst: []u8, offset: int, value: u64) {
	for i in 0 ..< 8 do dst[offset + i] = u8(value >> uint(i * 8))
}

@(private)
shared_session_get_u32 :: proc(src: []u8, offset: int) -> u32 {
	return u32(src[offset]) |
		u32(src[offset + 1]) << 8 |
		u32(src[offset + 2]) << 16 |
		u32(src[offset + 3]) << 24
}

@(private)
shared_session_get_u64 :: proc(src: []u8, offset: int) -> u64 {
	value: u64
	for i in 0 ..< 8 do value |= u64(src[offset + i]) << uint(i * 8)
	return value
}

@(private)
shared_session_hash :: proc(data: []u8) -> u64 {
	hash: u64 = 14695981039346656037
	for byte in data {
		hash ~= u64(byte)
		hash *= 1099511628211
	}
	return hash
}

@(private)
shared_session_copy_text :: proc(dst: []u8, text: string) -> u32 {
	count := min(len(text), len(dst))
	if count > 0 do copy(dst[:count], transmute([]u8)text[:count])
	return u32(count)
}

@(private)
shared_session_note_error :: proc(st: ^SHARED_SESSION, message: string) {
	st.error_len = shared_session_copy_text(st.error_buf[:], message)
}

@(private)
shared_session_clear_error :: proc(st: ^SHARED_SESSION) {
	st.error_buf = {}
	st.error_len = 0
}

@(private)
shared_session_error_text :: proc() -> string {
	st := &SHARED_SESSION_VALUE
	sync.mutex_lock(&st.mutex)
	defer sync.mutex_unlock(&st.mutex)
	return strings.clone(string(st.error_buf[:int(st.error_len)]), context.temp_allocator)
}

@(private)
shared_session_reset_sync_locked :: proc(st: ^SHARED_SESSION) {
	for &slot in st.reassembly {
		if slot.active || len(slot.buffer) > 0 {
			clear(&slot.buffer)
		}
		slot.active = false
		slot.peer = 0
		slot.transfer_id = 0
		slot.hash = 0
		slot.total = 0
		slot.received = 0
	}
	for item in st.pending_snapshots do delete(item.data, st.allocator)
	clear(&st.pending_snapshots)
	st.last_sent_hash = 0
	st.last_applied_hash = 0
	st.has_sent = false
	st.has_applied = false
	st.has_synced = false
	st.suppress_active = false
	st.suppress_revision = 0
	st.has_dirty = false
	st.dirty_since_ms = 0
	st.force_send = false
	st.last_client_count = 0
	st.hello_sent = false
	st.next_transfer_id = 0
	st.bytes_sent = 0
	st.bytes_received = 0
	st.snapshots_sent = 0
	st.snapshots_applied = 0
	st.last_seen_revision = LEVEL_AUTHORING_REVISION
}

@(private)
shared_session_register_rpc :: proc(st: ^SHARED_SESSION) -> bool {
	if !Core.engine_replication_rpc_set_user_data(rawptr(st)) do return false
	return Core.engine_replication_rpc_register(
		SHARED_SESSION_RPC_ID, "BF_Editor_Level.SharedSession", rawptr(shared_session_rpc_handler),
	)
}

@(private)
shared_session_parse_port :: proc(text: string) -> (u16, bool) {
	trimmed := strings.trim_space(text)
	if len(trimmed) == 0 do return 0, false
	value, ok := strconv.parse_u64(trimmed, 10)
	if !ok || value == 0 || value > 65535 do return 0, false
	return u16(value), true
}

@(private)
shared_session_parse_endpoint :: proc(
	text: string,
	default_port: u16,
) -> (host: string, port: u16, ok: bool) {
	trimmed := strings.trim_space(text)
	if len(trimmed) == 0 do return "", 0, false
	port = default_port
	if trimmed[0] == '[' {
		close := strings.index_byte(trimmed, ']')
		if close <= 1 do return "", 0, false
		host = trimmed[1:close]
		rest := trimmed[close + 1:]
		if len(rest) > 0 {
			if rest[0] != ':' do return "", 0, false
			parsed_port, parsed := shared_session_parse_port(rest[1:])
			if !parsed do return "", 0, false
			port = parsed_port
		}
	} else {
		colon_count := strings.count(trimmed, ":")
		switch colon_count {
		case 0:
			host = trimmed
		case 1:
			colon := strings.index_byte(trimmed, ':')
			host = trimmed[:colon]
			parsed_port, parsed := shared_session_parse_port(trimmed[colon + 1:])
			if !parsed do return "", 0, false
			port = parsed_port
		case:
			// Bare IPv6 literal without brackets and without a port.
			host = trimmed
		}
	}
	if len(host) == 0 do return "", 0, false
	for r in host {
		if r <= ' ' do return "", 0, false
	}
	if port == 0 do port = default_port
	if port == 0 do return "", 0, false
	return host, port, true
}

// shared_session_rpc_handler runs inside BF_REP's tick while its session lock
// is held. It only reassembles and queues complete snapshots; document apply
// happens later on the level step.
@(private)
shared_session_rpc_handler :: proc(
	message: ^Core.Replication_RPC_Message,
	user_data: rawptr,
) -> bool {
	st := cast(^SHARED_SESSION)user_data
	if st == nil || message == nil || len(message.payload) == 0 do return false
	payload := message.payload
	kind := payload[0]
	switch kind {
	case SHARED_SESSION_MSG_HELLO:
		sync.mutex_lock(&st.mutex)
		st.force_send = true
		st.has_dirty = true
		st.dirty_since_ms = 0
		sync.mutex_unlock(&st.mutex)
		return true

	case SHARED_SESSION_MSG_SNAPSHOT:
		if len(payload) < SHARED_SESSION_HEADER_SIZE do return false
		transfer_id := shared_session_get_u64(payload, 1)
		total := shared_session_get_u32(payload, 9)
		offset := shared_session_get_u32(payload, 13)
		hash := shared_session_get_u64(payload, 17)
		chunk := payload[SHARED_SESSION_HEADER_SIZE:]
		if total == 0 || total > SHARED_SESSION_MAX_SNAPSHOT do return false
		if len(chunk) == 0 || offset > total || int(offset) + len(chunk) > int(total) {
			return false
		}

		peer := u32(message.sender)
		sync.mutex_lock(&st.mutex)
		shared_session_ensure_locked(st)
		peer_slot := -1
		free_slot := -1
		for &slot, index in st.reassembly {
			if slot.active && slot.peer == peer {
				if slot.transfer_id == transfer_id {
					peer_slot = index
					break
				}
				if peer_slot < 0 do peer_slot = index
			}
			if !slot.active && free_slot < 0 do free_slot = index
		}
		slot_index := peer_slot >= 0 ? peer_slot : free_slot
		if slot_index < 0 {
			sync.mutex_unlock(&st.mutex)
			return false
		}
		slot := &st.reassembly[slot_index]
		if !slot.active || slot.transfer_id != transfer_id {
			slot.active = true
			slot.peer = peer
			slot.transfer_id = transfer_id
			slot.hash = hash
			slot.total = total
			slot.received = 0
			if slot.buffer == nil {
				slot.buffer = make([dynamic]u8, 0, int(total), st.allocator)
			}
			resize(&slot.buffer, int(total))
		}
		if slot.total != total || slot.hash != hash || slot.received != offset {
			slot.active = false
			slot.received = 0
			sync.mutex_unlock(&st.mutex)
			return false
		}
		copy(slot.buffer[int(offset):], chunk)
		slot.received += u32(len(chunk))
		if slot.received == slot.total {
			if shared_session_hash(slot.buffer[:]) == slot.hash {
				if len(st.pending_snapshots) >= SHARED_SESSION_MAX_PENDING_SNAPSHOTS {
					shared_session_note_error(st, "snapshot queue full")
				} else {
					completed := make([]u8, int(slot.total), st.allocator)
					copy(completed, slot.buffer[:])
					append(&st.pending_snapshots, Shared_Session_Pending_Snapshot{
						sender = peer,
						hash   = slot.hash,
						data   = completed,
					})
					st.bytes_received += u64(len(completed))
				}
			} else {
				shared_session_note_error(st, "snapshot checksum mismatch")
			}
			slot.active = false
			slot.received = 0
		}
		sync.mutex_unlock(&st.mutex)
		return true

	case:
		return false
	}
}

@(private)
shared_session_send_snapshot :: proc(data: []u8) -> bool {
	st := &SHARED_SESSION_VALUE
	if len(data) == 0 do return false
	hash := shared_session_hash(data)

	sync.mutex_lock(&st.mutex)
	role := st.role
	if role == .Offline {
		sync.mutex_unlock(&st.mutex)
		return false
	}
	st.next_transfer_id += 1
	transfer_id := st.next_transfer_id
	sync.mutex_unlock(&st.mutex)

	header_size := SHARED_SESSION_HEADER_SIZE
	frame := make([]u8, header_size + SHARED_SESSION_CHUNK_DATA_MAX, st.allocator)
	defer delete(frame, st.allocator)
	target: Core.Replication_RPC_Target = role == .Host ? .Multicast : .Server

	sent_ok := true
	offset := 0
	for offset < len(data) {
		chunk_len := min(SHARED_SESSION_CHUNK_DATA_MAX, len(data) - offset)
		size := header_size + chunk_len
		frame[0] = SHARED_SESSION_MSG_SNAPSHOT
		shared_session_put_u64(frame, 1, transfer_id)
		shared_session_put_u32(frame, 9, u32(len(data)))
		shared_session_put_u32(frame, 13, u32(offset))
		shared_session_put_u64(frame, 17, hash)
		copy(frame[header_size:size], data[offset:offset + chunk_len])
		if !Core.engine_replication_rpc_send_ex(
			SHARED_SESSION_RPC_ID, target, 0, frame[:size],
		) {
			sent_ok = false
			break
		}
		offset += chunk_len
	}
	if !sent_ok do return false

	sync.mutex_lock(&st.mutex)
	st.last_sent_hash = hash
	st.has_sent = true
	st.has_dirty = false
	st.dirty_since_ms = 0
	st.force_send = false
	st.bytes_sent += u64(len(data))
	st.snapshots_sent += 1
	count := st.snapshots_sent
	sync.mutex_unlock(&st.mutex)
	if count == 1 || count % 32 == 0 {
		fmt.printfln("[BF_Editor_Level] shared session sent snapshot #%d (%d bytes)", count, len(data))
	}
	return true
}

@(private)
shared_session_stop_direct :: proc() {
	st := &SHARED_SESSION_VALUE
	_ = Core.engine_replication_stop()
	sync.mutex_lock(&st.mutex)
	st.role = .Offline
	shared_session_free_config_locked(st)
	shared_session_clear_error(st)
	shared_session_reset_sync_locked(st)
	sync.mutex_unlock(&st.mutex)
	fmt.printfln("[BF_Editor_Level] shared session stopped")
}

@(private)
shared_session_apply_host :: proc(host: string, port: u16) -> bool {
	st := &SHARED_SESSION_VALUE
	port := port
	_ = Core.engine_replication_stop()
	if !level_doc_open() {
		sync.mutex_lock(&st.mutex)
		st.role = .Offline
		shared_session_note_error(st, "open a level before hosting a shared session")
		sync.mutex_unlock(&st.mutex)
		return false
	}
	bind_host := host
	if len(bind_host) == 0 do bind_host = "0.0.0.0"
	if port == 0 do port = SHARED_SESSION_DEFAULT_PORT
	if !shared_session_register_rpc(st) {
		sync.mutex_lock(&st.mutex)
		st.role = .Offline
		shared_session_note_error(st, "replication service unavailable")
		sync.mutex_unlock(&st.mutex)
		return false
	}
	config := Core.session_config_default()
	config.mode = .Dedicated_Server
	config.port = port
	config.max_players = SHARED_SESSION_MAX_PLAYERS
	config.server_name = "Shared Session"
	config.local_only = false
	sync.mutex_lock(&st.mutex)
	shared_session_set_config_locked(st, bind_host, filepath.stem(LEVEL_DOC_VALUE.path))
	config.host = st.config_host
	config.map_key = st.config_map_key
	sync.mutex_unlock(&st.mutex)
	if !Core.engine_replication_start_dedicated_server(config) {
		message := fmt.tprintf("could not host shared session on %s:%d", bind_host, int(port))
		sync.mutex_lock(&st.mutex)
		st.role = .Offline
		shared_session_free_config_locked(st)
		shared_session_note_error(st, message)
		sync.mutex_unlock(&st.mutex)
		return false
	}
	sync.mutex_lock(&st.mutex)
	shared_session_reset_sync_locked(st)
	st.role = .Host
	shared_session_clear_error(st)
	st.remote_host_len = shared_session_copy_text(st.remote_host[:], bind_host)
	st.remote_port = port
	sync.mutex_unlock(&st.mutex)
	fmt.printfln("[BF_Editor_Level] shared session hosting on %s:%d", bind_host, int(port))
	return true
}

@(private)
shared_session_apply_join :: proc(host: string, port: u16) -> bool {
	st := &SHARED_SESSION_VALUE
	host := host
	port := port
	_ = Core.engine_replication_stop()
	if !level_doc_open() {
		sync.mutex_lock(&st.mutex)
		st.role = .Offline
		shared_session_note_error(st, "open a level before joining a shared session")
		sync.mutex_unlock(&st.mutex)
		return false
	}
	if len(host) == 0 do host = "127.0.0.1"
	if port == 0 do port = SHARED_SESSION_DEFAULT_PORT
	if !shared_session_register_rpc(st) {
		sync.mutex_lock(&st.mutex)
		st.role = .Offline
		shared_session_note_error(st, "replication service unavailable")
		sync.mutex_unlock(&st.mutex)
		return false
	}
	config := Core.session_config_default()
	config.mode = .Client
	config.port = port
	config.max_players = 1
	config.local_only = false
	sync.mutex_lock(&st.mutex)
	shared_session_set_config_locked(st, host, filepath.stem(LEVEL_DOC_VALUE.path))
	config.host = st.config_host
	config.map_key = st.config_map_key
	sync.mutex_unlock(&st.mutex)
	if !Core.engine_replication_connect_client(config) {
		message := fmt.tprintf("could not join shared session at %s:%d", host, int(port))
		sync.mutex_lock(&st.mutex)
		st.role = .Offline
		shared_session_free_config_locked(st)
		shared_session_note_error(st, message)
		sync.mutex_unlock(&st.mutex)
		return false
	}
	sync.mutex_lock(&st.mutex)
	shared_session_reset_sync_locked(st)
	st.role = .Client
	shared_session_clear_error(st)
	st.remote_host_len = shared_session_copy_text(st.remote_host[:], host)
	st.remote_port = port
	sync.mutex_unlock(&st.mutex)
	fmt.printfln("[BF_Editor_Level] shared session joining %s:%d", host, int(port))
	return true
}

@(private)
shared_session_deferred_apply :: proc(user_data: rawptr) {
	st := cast(^SHARED_SESSION)user_data
	if st == nil do return

	sync.mutex_lock(&st.mutex)
	op := st.pending_op
	st.pending_op = .None
	host := st.pending_host
	st.pending_host = ""
	port := st.pending_port
	st.pending_port = 0
	sync.mutex_unlock(&st.mutex)
	defer if len(host) > 0 do delete(host, st.allocator)

	switch op {
	case .None:
	case .Stop:
		shared_session_stop_direct()
	case .Host:
		if !shared_session_apply_host(host, port) {
			fmt.eprintfln("[BF_Editor_Level] shared session host failed: %s", shared_session_error_text())
		}
	case .Join:
		if !shared_session_apply_join(host, port) {
			fmt.eprintfln("[BF_Editor_Level] shared session join failed: %s", shared_session_error_text())
		}
	}
}

@(private)
shared_session_queue_op :: proc(
	op: SHARED_SESSION_OP,
	host: string,
	port: u16,
) -> bool {
	st := &SHARED_SESSION_VALUE
	sync.mutex_lock(&st.mutex)
	shared_session_ensure_locked(st)
	if len(st.pending_host) > 0 {
		delete(st.pending_host, st.allocator)
		st.pending_host = ""
	}
	if len(host) > 0 do st.pending_host = strings.clone(host, st.allocator)
	st.pending_op = op
	st.pending_port = port
	shared_session_clear_error(st)
	sync.mutex_unlock(&st.mutex)
	if !Core.engine_runtime_defer(shared_session_deferred_apply, rawptr(st)) {
		sync.mutex_lock(&st.mutex)
		st.pending_op = .None
		if len(st.pending_host) > 0 {
			delete(st.pending_host, st.allocator)
			st.pending_host = ""
		}
		shared_session_note_error(st, "engine runtime unavailable")
		sync.mutex_unlock(&st.mutex)
		fmt.eprintln("[BF_Editor_Level] shared session queue failed: engine runtime unavailable")
		return false
	}
	return true
}

@(private)
shared_session_auto_start_if_requested :: proc() {
	st := &SHARED_SESSION_VALUE
	sync.mutex_lock(&st.mutex)
	if st.auto_checked {
		sync.mutex_unlock(&st.mutex)
		return
	}
	sync.mutex_unlock(&st.mutex)
	if !level_doc_open() do return

	env_host := os.get_env("BF_SHARED_SESSION_HOST", context.allocator)
	defer if len(env_host) > 0 do delete(env_host, context.allocator)
	env_join := os.get_env("BF_SHARED_SESSION_JOIN", context.allocator)
	defer if len(env_join) > 0 do delete(env_join, context.allocator)

	sync.mutex_lock(&st.mutex)
	if st.auto_checked {
		sync.mutex_unlock(&st.mutex)
		return
	}
	st.auto_checked = true
	sync.mutex_unlock(&st.mutex)

	if len(env_host) == 0 && len(env_join) == 0 do return
	if len(env_host) > 0 {
		host, port, ok := shared_session_parse_endpoint(env_host, SHARED_SESSION_DEFAULT_PORT)
		if ok do _ = shared_session_queue_op(.Host, host, port)
		return
	}
	if len(env_join) > 0 {
		host, port, ok := shared_session_parse_endpoint(env_join, SHARED_SESSION_DEFAULT_PORT)
		if ok do _ = shared_session_queue_op(.Join, host, port)
	}
}

// shared_session_step runs from the level UI system (main document owner).
@(private)
shared_session_step :: proc() {
	st := &SHARED_SESSION_VALUE
	sync.mutex_lock(&st.mutex)
	role := st.role
	sync.mutex_unlock(&st.mutex)
	if role == .Offline {
		shared_session_auto_start_if_requested()
		sync.mutex_lock(&st.mutex)
		role = st.role
		sync.mutex_unlock(&st.mutex)
	}
	if role == .Offline do return

	rep_status: Core.Replication_Service_Status
	has_rep := Core.engine_replication_status(&rep_status)
	now_ms := shared_session_now_ms()

	// Drain completed snapshots and apply them on the document thread.
	drained: [dynamic]Shared_Session_Pending_Snapshot
	sync.mutex_lock(&st.mutex)
	for item in st.pending_snapshots do append(&drained, item)
	clear(&st.pending_snapshots)
	sync.mutex_unlock(&st.mutex)
	for item in drained {
		skip := false
		sync.mutex_lock(&st.mutex)
		if (st.has_sent && st.last_sent_hash == item.hash) ||
		   (st.has_applied && st.last_applied_hash == item.hash) {
			skip = true
			if st.role == .Client do st.has_synced = true
		}
		sync.mutex_unlock(&st.mutex)
		if skip {
			delete(item.data, st.allocator)
			continue
		}
		if !level_file_decode(item.data) {
			sync.mutex_lock(&st.mutex)
			shared_session_note_error(st, "could not apply shared snapshot")
			sync.mutex_unlock(&st.mutex)
			delete(item.data, st.allocator)
			continue
		}
		revision := LEVEL_AUTHORING_REVISION
		sync.mutex_lock(&st.mutex)
		st.last_applied_hash = item.hash
		st.has_applied = true
		st.has_synced = true
		st.snapshots_applied += 1
		if st.role == .Client {
			st.last_seen_revision = revision
			st.suppress_active = true
			st.suppress_revision = revision
			st.has_dirty = false
			st.dirty_since_ms = 0
			st.force_send = false
		}
		applied_count := st.snapshots_applied
		sync.mutex_unlock(&st.mutex)
		if applied_count == 1 || applied_count % 32 == 0 {
			fmt.printfln(
				"[BF_Editor_Level] shared session applied snapshot #%d (%d bytes)",
				applied_count, len(item.data),
			)
		}
		delete(item.data, st.allocator)
	}
	delete(drained)

	if !has_rep do return

	connected := false
	peer_count := rep_status.client_count
	switch role {
	case .Host:
		if rep_status.state == .Running && rep_status.mode == .Dedicated_Server {
			connected = true
		}
	case .Client:
		connected = rep_status.state == .Running && rep_status.mode == .Client &&
			rep_status.client_count > 0
	case .Offline:
	}

	// Peer-presence edges drive initial sync and hello.
	sync.mutex_lock(&st.mutex)
	if role == .Host {
		if peer_count > st.last_client_count {
			st.force_send = true
			st.has_dirty = true
			st.dirty_since_ms = 0
		}
		st.last_client_count = peer_count
	} else if role == .Client {
		if connected && !st.hello_sent {
			st.hello_sent = true
			send_hello := true
			sync.mutex_unlock(&st.mutex)
			if send_hello {
				hello: [1]u8 = {SHARED_SESSION_MSG_HELLO}
				if !Core.engine_replication_rpc_send_ex(
					SHARED_SESSION_RPC_ID, .Server, 0, hello[:],
				) {
					sync.mutex_lock(&st.mutex)
					st.hello_sent = false
					sync.mutex_unlock(&st.mutex)
				}
			}
			sync.mutex_lock(&st.mutex)
		} else if !connected && st.hello_sent {
			st.hello_sent = false
			st.has_synced = false
		}
	}

	current_revision := LEVEL_AUTHORING_REVISION
	if current_revision != st.last_seen_revision {
		if st.suppress_active && current_revision == st.suppress_revision {
			st.suppress_active = false
			st.last_seen_revision = current_revision
		} else {
			st.last_seen_revision = current_revision
			can_send := role == .Host || (role == .Client && st.has_synced)
			if can_send {
				st.has_dirty = true
				st.dirty_since_ms = now_ms
			}
		}
	}

	should_send := false
	if connected {
		force := st.force_send && (role == .Host ? peer_count > 0 : st.has_synced)
		debounced := st.has_dirty && now_ms >= st.dirty_since_ms + SHARED_SESSION_DEBOUNCE_MS
		should_send = force || debounced
	}
	sync.mutex_unlock(&st.mutex)

	if should_send {
		if data, ok := level_file_encode(); ok {
			defer delete(data, EXT.allocator)
			if !shared_session_send_snapshot(data) {
				sync.mutex_lock(&st.mutex)
				st.dirty_since_ms = now_ms
				sync.mutex_unlock(&st.mutex)
			}
		}
	}
}

@(private)
shared_session_shutdown :: proc() {
	st := &SHARED_SESSION_VALUE
	sync.mutex_lock(&st.mutex)
	pending_op := st.pending_op
	st.pending_op = .None
	if len(st.pending_host) > 0 {
		delete(st.pending_host, st.allocator)
		st.pending_host = ""
	}
	role := st.role
	sync.mutex_unlock(&st.mutex)

	if role != .Offline || pending_op != .None {
		_ = Core.engine_replication_stop()
	}
	sync.mutex_lock(&st.mutex)
	st.role = .Offline
	shared_session_free_config_locked(st)
	shared_session_reset_sync_locked(st)
	for &slot in st.reassembly {
		if len(slot.buffer) > 0 do delete(slot.buffer)
		slot.buffer = nil
	}
	delete(st.pending_snapshots)
	st.pending_snapshots = nil
	shared_session_clear_error(st)
	sync.mutex_unlock(&st.mutex)
}

// ============================================================================
// Level_Service_ABI v2 shared-session hooks
// ============================================================================

@(private)
shared_session_request_host :: proc(
	instance: rawptr,
	host: string,
	port: u16,
) -> bool {
	ls := level_service_state(instance)
	if ls == nil || !ls.active do return false
	actual_port := port == 0 ? SHARED_SESSION_DEFAULT_PORT : port
	bind_host := len(host) == 0 ? "0.0.0.0" : host
	return shared_session_queue_op(.Host, bind_host, actual_port)
}

@(private)
shared_session_request_join :: proc(
	instance: rawptr,
	host: string,
	port: u16,
) -> bool {
	ls := level_service_state(instance)
	if ls == nil || !ls.active do return false
	actual_port := port == 0 ? SHARED_SESSION_DEFAULT_PORT : port
	join_host := len(host) == 0 ? "127.0.0.1" : host
	return shared_session_queue_op(.Join, join_host, actual_port)
}

@(private)
shared_session_request_stop :: proc(instance: rawptr) -> bool {
	ls := level_service_state(instance)
	if ls == nil || !ls.active do return false
	return shared_session_queue_op(.Stop, "", 0)
}

@(private)
shared_session_request_sync :: proc(instance: rawptr) -> bool {
	ls := level_service_state(instance)
	if ls == nil || !ls.active do return false
	st := &SHARED_SESSION_VALUE
	sync.mutex_lock(&st.mutex)
	if st.role == .Offline {
		sync.mutex_unlock(&st.mutex)
		return false
	}
	st.force_send = true
	st.has_dirty = true
	st.dirty_since_ms = 0
	sync.mutex_unlock(&st.mutex)
	return true
}

@(private)
shared_session_status_query :: proc(
	instance: rawptr,
	out: ^CoreEditor.Shared_Session_Status,
) -> bool {
	ls := level_service_state(instance)
	if ls == nil || !ls.active || out == nil do return false
	st := &SHARED_SESSION_VALUE

	rep_status: Core.Replication_Service_Status
	has_rep := Core.engine_replication_status(&rep_status)

	sync.mutex_lock(&st.mutex)
	role := st.role
	host_len := int(st.remote_host_len)
	remote_host := string(st.remote_host[:host_len])
	remote_port := st.remote_port
	error_len := int(st.error_len)
	error_text := string(st.error_buf[:error_len])
	bytes_sent := st.bytes_sent
	bytes_received := st.bytes_received
	has_synced := st.has_synced
	snapshots_sent := st.snapshots_sent
	snapshots_applied := st.snapshots_applied
	sync.mutex_unlock(&st.mutex)

	out^ = {}
	out.bytes_sent = bytes_sent
	out.bytes_received = bytes_received
	out.revision = LEVEL_AUTHORING_REVISION
	out.error_len = shared_session_copy_text(out.error[:], error_text)

	switch role {
	case .Offline:
		out.state = error_len > 0 ? .Failed : .Offline
		out.summary_len = shared_session_copy_text(out.summary[:], error_len > 0 ? "Shared session failed" : "Offline")
	case .Host:
		out.local_host = true
		if !has_rep || rep_status.state == .Failed {
			out.state = .Failed
			if out.error_len == 0 {
				out.error_len = shared_session_copy_text(out.error[:], "host session stopped unexpectedly")
			}
		} else {
			out.state = .Hosting
		}
		out.peer_count = has_rep ? rep_status.client_count : 0
		summary := fmt.tprintf(
			"Hosting %s:%d | %d peer(s) | snapshots sent %d / applied %d%s",
			remote_host, int(remote_port), out.peer_count,
			snapshots_sent, snapshots_applied, has_synced ? " | synced" : "",
		)
		out.summary_len = shared_session_copy_text(out.summary[:], summary)
	case .Client:
		connected := has_rep && rep_status.state == .Running &&
			rep_status.mode == .Client && rep_status.client_count > 0
		out.state = connected ? .Connected : .Connecting
		out.peer_count = connected ? 1 : 0
		summary := fmt.tprintf("Connecting to %s:%d", remote_host, int(remote_port))
		if connected {
			summary = fmt.tprintf(
				"Connected to %s:%d | snapshots sent %d / applied %d%s",
				remote_host, int(remote_port), snapshots_sent, snapshots_applied,
				has_synced ? " | synced" : "",
			)
		}
		out.summary_len = shared_session_copy_text(out.summary[:], summary)
	}
	return true
}
