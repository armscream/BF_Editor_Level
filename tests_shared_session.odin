package BF_Editor_Level

import "core:strings"
import "core:sync"
import "core:testing"

import Core "../../Core"
import CoreEditor "../../Core/Editor"

@(test)
test_shared_session_parse_endpoint_forms :: proc(t: ^testing.T) {
	host, port, ok := shared_session_parse_endpoint("127.0.0.1:14600", SHARED_SESSION_DEFAULT_PORT)
	testing.expect(t, ok)
	testing.expect_value(t, host, "127.0.0.1")
	testing.expect_value(t, port, u16(14600))

	host, port, ok = shared_session_parse_endpoint("play.example", SHARED_SESSION_DEFAULT_PORT)
	testing.expect(t, ok)
	testing.expect_value(t, host, "play.example")
	testing.expect_value(t, port, SHARED_SESSION_DEFAULT_PORT)

	host, port, ok = shared_session_parse_endpoint("[::1]:14601", SHARED_SESSION_DEFAULT_PORT)
	testing.expect(t, ok)
	testing.expect_value(t, host, "::1")
	testing.expect_value(t, port, u16(14601))

	_, _, ok = shared_session_parse_endpoint("", SHARED_SESSION_DEFAULT_PORT)
	testing.expect(t, !ok)
	_, _, ok = shared_session_parse_endpoint("host with space:14600", SHARED_SESSION_DEFAULT_PORT)
	testing.expect(t, !ok)
	_, _, ok = shared_session_parse_endpoint("host:0", SHARED_SESSION_DEFAULT_PORT)
	testing.expect(t, !ok)
	_, _, ok = shared_session_parse_endpoint("host:notaport", SHARED_SESSION_DEFAULT_PORT)
	testing.expect(t, !ok)
}

@(private)
test_shared_session_make_chunk :: proc(
	frame: []u8,
	kind: u8,
	transfer_id: u64,
	total: u32,
	offset: u32,
	hash: u64,
	chunk: []u8,
) -> []u8 {
	expected := SHARED_SESSION_HEADER_SIZE + len(chunk)
	assert(len(frame) >= expected)
	frame[0] = kind
	shared_session_put_u64(frame, 1, transfer_id)
	shared_session_put_u32(frame, 9, total)
	shared_session_put_u32(frame, 13, offset)
	shared_session_put_u64(frame, 17, hash)
	copy(frame[SHARED_SESSION_HEADER_SIZE:expected], chunk)
	return frame[:expected]
}

@(test)
test_shared_session_rpc_reassembles_chunks_and_verifies_hash :: proc(t: ^testing.T) {
	st: SHARED_SESSION
	st.allocator = context.allocator
	st.pending_snapshots = make([dynamic]Shared_Session_Pending_Snapshot, 0, 4, context.allocator)
	defer {
		for item in st.pending_snapshots do delete(item.data, st.allocator)
		delete(st.pending_snapshots)
		for &slot in st.reassembly {
			if len(slot.buffer) > 0 do delete(slot.buffer)
		}
	}

	payload := strings.clone("shared level snapshot payload", context.allocator)
	defer delete(payload)
	data := transmute([]u8)payload
	hash := shared_session_hash(data)
	split := 8

	frame_buf: [SHARED_SESSION_HEADER_SIZE + 64]u8
	chunk0 := test_shared_session_make_chunk(
		frame_buf[:], SHARED_SESSION_MSG_SNAPSHOT, 7, u32(len(data)), 0, hash, data[:split],
	)
	message := Core.Replication_RPC_Message {
		id     = SHARED_SESSION_RPC_ID,
		target = .Server,
		sender = 3,
		payload = chunk0,
	}
	testing.expect(t, shared_session_rpc_handler(&message, &st))
	testing.expect_value(t, len(st.pending_snapshots), 0)

	chunk1 := test_shared_session_make_chunk(
		frame_buf[:], SHARED_SESSION_MSG_SNAPSHOT, 7, u32(len(data)), u32(split), hash, data[split:],
	)
	message.payload = chunk1
	testing.expect(t, shared_session_rpc_handler(&message, &st))
	testing.expect_value(t, len(st.pending_snapshots), 1)
	if len(st.pending_snapshots) == 1 {
		item := st.pending_snapshots[0]
		testing.expect_value(t, item.sender, u32(3))
		testing.expect_value(t, item.hash, hash)
		testing.expect_value(t, len(item.data), len(data))
		testing.expect(t, string(item.data) == payload)
	}
	testing.expect_value(t, st.bytes_received, u64(len(data)))
}

@(test)
test_shared_session_rpc_rejects_corrupt_snapshot_and_handles_hello :: proc(t: ^testing.T) {
	st: SHARED_SESSION
	st.allocator = context.allocator
	st.pending_snapshots = make([dynamic]Shared_Session_Pending_Snapshot, 0, 4, context.allocator)
	defer {
		for item in st.pending_snapshots do delete(item.data, st.allocator)
		delete(st.pending_snapshots)
		for &slot in st.reassembly {
			if len(slot.buffer) > 0 do delete(slot.buffer)
		}
	}

	payload := strings.clone("corrupt me", context.allocator)
	defer delete(payload)
	data := transmute([]u8)payload
	frame_buf: [SHARED_SESSION_HEADER_SIZE + 32]u8
	frame := test_shared_session_make_chunk(
		frame_buf[:], SHARED_SESSION_MSG_SNAPSHOT, 9, u32(len(data)), 0, 1234, data,
	)
	message := Core.Replication_RPC_Message {
		id     = SHARED_SESSION_RPC_ID,
		target = .Server,
		sender = 4,
		payload = frame,
	}
	testing.expect(t, shared_session_rpc_handler(&message, &st))
	testing.expect_value(t, len(st.pending_snapshots), 0)
	testing.expect(t, st.error_len > 0)
	testing.expect(t, string(st.error_buf[:int(st.error_len)]) == "snapshot checksum mismatch")

	hello: [1]u8 = {SHARED_SESSION_MSG_HELLO}
	message.payload = hello[:]
	testing.expect(t, shared_session_rpc_handler(&message, &st))
	testing.expect(t, st.force_send)
	testing.expect(t, st.has_dirty)
}

@(test)
test_shared_session_status_reports_offline_and_failed :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	LEVEL_SERVICE_STATE_VALUE = {active = true}
	defer LEVEL_SERVICE_STATE_VALUE = {}
	shared_session_init(context.allocator)
	defer shared_session_shutdown()
	SHARED_SESSION_VALUE.role = .Offline
	SHARED_SESSION_VALUE.error_len = 0

	instance := rawptr(&LEVEL_SERVICE_STATE_VALUE)
	status: CoreEditor.Shared_Session_Status
	testing.expect(t, shared_session_status_query(instance, &status))
	testing.expect_value(t, status.state, CoreEditor.Shared_Session_State.Offline)
	testing.expect_value(t, status.error_len, u32(0))

	shared_session_note_error(&SHARED_SESSION_VALUE, "bind failed")
	testing.expect(t, shared_session_status_query(instance, &status))
	testing.expect_value(t, status.state, CoreEditor.Shared_Session_State.Failed)
	testing.expect(t, string(status.error[:int(status.error_len)]) == "bind failed")
	testing.expect(t, string(status.summary[:int(status.summary_len)]) == "Shared session failed")
}
