#include "shared/io.hpp"
#include <iostream>
#include <poll.h>
#include <sys/socket.h>
// Stdio is newline-delimited JSON. Daemon framing stays on its private socket.
// The independent read sides let cancellations and tool-list notifications pass
// while an earlier tools/call is waiting for the user.
int mcp_bridge(int fd) {
  using namespace side2;
  uint64_t seq = 1;
  std::string input;
  bool eof = false;
  for (;;) {
    pollfd fds[] = {{eof ? -1 : STDIN_FILENO, POLLIN, 0}, {fd, POLLIN, 0}};
    int ready = poll(fds, 2, -1);
    if (ready < 0 && errno == EINTR)
      continue;
    sys_check(ready >= 0, "MCP bridge poll");
    if (fds[1].revents & POLLIN) {
      char next;
      if (recv(fd, &next, 1, MSG_PEEK) == 0)
        return eof ? 0 : 1;
      auto p = receive_packet(fd);
      if (auto r = std::get_if<McpResponse>(&p.message))
        std::cout << r->json << '\n' << std::flush;
      else if (auto n = std::get_if<McpNotification>(&p.message))
        std::cout << n->json << '\n' << std::flush;
      else if (auto e = std::get_if<ErrorResponse>(&p.message))
        throw std::runtime_error(e->message);
    } else if (fds[1].revents & (POLLHUP | POLLERR))
      return eof ? 0 : 1;
    if (fds[0].revents & (POLLIN | POLLHUP)) {
      char bytes[32768];
      auto n = read(STDIN_FILENO, bytes, sizeof bytes);
      if (n < 0 && errno == EINTR)
        continue;
      sys_check(n >= 0, "read MCP stdin");
      if (n == 0) {
        eof = true;
        shutdown(fd, SHUT_WR);
        continue;
      }
      input.append(bytes, n);
      size_t at = 0, end;
      while ((end = input.find('\n', at)) != input.npos) {
        if (end > at)
          send_packet(fd, {{++seq}, McpRequest{input.substr(at, end - at)}});
        at = end + 1;
      }
      input.erase(0, at);
      if (input.size() > max_frame - 64)
        throw std::runtime_error("MCP input exceeds frame limit");
    }
  }
}
