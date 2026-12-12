#pragma once
// `side2ctl ws-serve`: Phone Protocol v1 (docs/PHONE_PROTOCOL.md).
//
// A self-contained RFC 6455 WebSocket server (epoll + POSIX sockets, inline
// SHA-1/Base64, no new dependencies) that authenticates phones with a bearer
// token and translates UTF-8 JSON text frames to and from side2d's binary
// protocol. Every phone connection gets its own daemon connection, so attach
// state, frame coalescing and backpressure stay per client inside side2d.
#include <cstdint>
#include <string>
#include <string_view>

namespace side2::phone {

// argv[0..argc) are the arguments after "ws-serve"; socket_path is the daemon
// socket side2ctl would use (overridable with --socket).
int ws_serve_main(int argc, char **argv, const std::string &socket_path);

// Exposed for tests and tooling.
std::string sha1(std::string_view data); // 20 raw bytes
std::string base64(std::string_view data);
std::string websocket_accept(std::string_view client_key);
bool constant_time_equal(std::string_view a, std::string_view b);
// Length of the longest prefix that does not end inside a UTF-8 sequence.
size_t utf8_complete_prefix(std::string_view s);
std::string default_token_path();

} // namespace side2::phone
