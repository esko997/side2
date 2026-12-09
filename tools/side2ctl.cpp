#include "shared/io.hpp"
#include <iostream>

using namespace side2;
int mcp_bridge(int fd);
int main(int argc, char **argv) {
  try {
    int i = 1;
    std::string path = default_socket();
    if (i + 1 < argc && std::string_view(argv[i]) == "--socket") {
      path = argv[i + 1];
      i += 2;
    }
    std::string cmd = i < argc ? argv[i++] : "status";
    auto sock = connect_local(path);
    uint64_t seq = 0;
    auto call = [&](Message m) {
      send_packet(sock.fd, {{++seq}, std::move(m)});
      for (;;) {
        auto p = receive_packet(sock.fd);
        if (p.request_id.value != seq)
          continue;
        if (auto *e = std::get_if<ErrorResponse>(&p.message))
          throw std::runtime_error(e->message);
        return p.message;
      }
    };
    auto w = std::get<Welcome>(
        call(Hello{protocol_version, cmd == "mcp" ? "side2-mcp" : "side2ctl"}));
    if (cmd == "mcp")
      return mcp_bridge(sock.fd);
    if (cmd == "status")
      std::cout << "daemon " << w.daemon_id.value << "  terminals "
                << w.terminals.size() << "  buffers " << w.buffers.size()
                << "  layout rev " << w.layout.layout_rev << '\n';
    else if (cmd == "buf-list") {
      for (auto &b : w.buffers)
        std::cout << b.buffer_id.value << " rev " << b.buffer_rev.value << " "
                  << (b.dirty ? "modified " : "") << b.path << '\n';
    } else if (cmd == "term-list") {
      for (auto &t : w.terminals)
        std::cout << t.session_id.value << " " << t.cols << "x" << t.rows << " "
                  << (t.alive ? "running" : "exited") << '\n';
    } else if (cmd == "term-new") {
      TerminalCreate create;
      while (i < argc)
        create.argv.emplace_back(argv[i++]);
      std::cout << std::get<TerminalCreated>(call(create)).session_id.value
                << '\n';
    } else if (cmd == "buf-open") {
      std::cout << std::get<BufferSnapshot>(
                       call(BufferOpen{i < argc ? argv[i] : ""}))
                       .buffer_id.value
                << '\n';
    } else
      throw std::runtime_error(
          "commands: mcp | status | term-list | term-new [program args...] | "
          "buf-list | buf-open [path]");
    return 0;
  } catch (const std::exception &e) {
    std::cerr << "side2ctl: " << e.what() << '\n';
    return 1;
  }
}
