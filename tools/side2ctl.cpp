#include "shared/io.hpp"
#include <algorithm>
#include <array>
#include <csignal>
#include <cstring>
#include <deque>
#include <fcntl.h>
#include <filesystem>
#include <iostream>
#include <poll.h>
#include <unistd.h>

using namespace side2;
int mcp_bridge(int fd);

namespace {
void set_nonblock(int fd) {
  int flags = fcntl(fd, F_GETFL, 0);
  if (flags >= 0)
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

std::string cell_utf8(const Cell &c) {
  std::string out;
  for (uint32_t cp : c.grapheme) {
    if (cp < 0x80) {
      out.push_back(char(cp));
    } else if (cp < 0x800) {
      out.push_back(char(0xC0 | (cp >> 6)));
      out.push_back(char(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
      out.push_back(char(0xE0 | (cp >> 12)));
      out.push_back(char(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(char(0x80 | (cp & 0x3F)));
    } else if (cp <= 0x10FFFF) {
      out.push_back(char(0xF0 | (cp >> 18)));
      out.push_back(char(0x80 | ((cp >> 12) & 0x3F)));
      out.push_back(char(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(char(0x80 | (cp & 0x3F)));
    }
  }
  return out.empty() ? " " : out;
}

std::string row_plain(const Row &row) {
  std::string line;
  for (const auto &c : row.cells) {
    if (c.wide >= 2)
      continue;
    line += cell_utf8(c);
  }
  while (!line.empty() && line.back() == ' ')
    line.pop_back();
  return line;
}

int stdio_connect_bridge(int sock_fd) {
  signal(SIGPIPE, SIG_IGN);
  set_nonblock(STDIN_FILENO);
  set_nonblock(STDOUT_FILENO);
  set_nonblock(sock_fd);

  std::deque<char> to_sock, to_out;
  bool in_eof = false, sock_eof = false;
  constexpr size_t kHighWater = 1 << 20;
  std::array<char, 32768> buf{};

  while (!(in_eof && to_sock.empty()) && !(sock_eof && to_out.empty())) {
    pollfd pfds[3]{};
    pfds[0].fd = (!in_eof && to_sock.size() < kHighWater) ? STDIN_FILENO : -1;
    pfds[0].events = POLLIN;
    pfds[1].fd = sock_fd;
    pfds[1].events =
        ((!sock_eof && to_out.size() < kHighWater) ? POLLIN : 0) |
        (!to_sock.empty() ? POLLOUT : 0);
    pfds[2].fd = !to_out.empty() ? STDOUT_FILENO : -1;
    pfds[2].events = POLLOUT;

    int rc = poll(pfds, 3, -1);
    if (rc < 0) {
      if (errno == EINTR)
        continue;
      return 1;
    }

    if (pfds[0].fd >= 0 && (pfds[0].revents & (POLLIN | POLLHUP | POLLERR))) {
      ssize_t n = read(STDIN_FILENO, buf.data(), buf.size());
      if (n > 0)
        to_sock.insert(to_sock.end(), buf.data(), buf.data() + n);
      else if (n == 0 || (errno != EAGAIN && errno != EINTR))
        in_eof = true;
    }

    if (pfds[1].revents & (POLLIN | POLLHUP | POLLERR)) {
      ssize_t n = read(sock_fd, buf.data(), buf.size());
      if (n > 0)
        to_out.insert(to_out.end(), buf.data(), buf.data() + n);
      else if (n == 0 || (errno != EAGAIN && errno != EINTR))
        sock_eof = true;
    }

    if (!to_sock.empty() && (pfds[1].revents & POLLOUT)) {
      size_t chunk = std::min(to_sock.size(), buf.size());
      for (size_t k = 0; k < chunk; ++k)
        buf[k] = to_sock[k];
      ssize_t n = write(sock_fd, buf.data(), chunk);
      if (n > 0)
        to_sock.erase(to_sock.begin(), to_sock.begin() + n);
      else if (n < 0 && errno != EAGAIN && errno != EINTR)
        return 1;
    }

    if (!to_out.empty() && (pfds[2].revents & (POLLOUT | POLLERR | POLLHUP))) {
      size_t chunk = std::min(to_out.size(), buf.size());
      for (size_t k = 0; k < chunk; ++k)
        buf[k] = to_out[k];
      ssize_t n = write(STDOUT_FILENO, buf.data(), chunk);
      if (n > 0)
        to_out.erase(to_out.begin(), to_out.begin() + n);
      else if (n < 0 && errno != EAGAIN && errno != EINTR)
        return 1;
    }
  }
  return 0;
}

void usage() {
  throw std::runtime_error(
      "commands:\n"
      "  connect | mcp | status\n"
      "  term-list | term-new [program args...]\n"
      "  buf-list | buf-open [path]\n"
      "  space ls | space new <name> [--cwd DIR] | space rm <id>\n"
      "  tab ls [--space ID] | tab new [--space ID] [--title T] [--cwd DIR] [--cmd ...] | tab close <id>\n"
      "  run [--space ID] [--cwd DIR] [--title T] [--label k=v] [--keep] [--bg] <cmd...>\n"
      "  read <session_id> [--lines N]\n"
      "  send <session_id> <text> | interrupt <session_id>\n"
      "  register-session <session_id> --harness <name> --external-id <id> [--cwd DIR]");
}
} // namespace

#ifdef SIDE2_UNIFIED_BINARY
int side2_ctl_main(int argc, char **argv) {
#else
int main(int argc, char **argv) {
#endif
  try {
    int i = 1;
    std::string path = default_socket();
    if (i + 1 < argc && std::string_view(argv[i]) == "--socket") {
      path = argv[i + 1];
      i += 2;
    }
    std::string cmd = i < argc ? argv[i++] : "status";
    if (cmd == "--help" || cmd == "-h") {
      usage();
    }
    auto sock = connect_local(path);
    if (cmd == "connect")
      return stdio_connect_bridge(sock.fd);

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

    if (cmd == "status") {
      auto ws = std::get<WorkspaceState>(call(WorkspaceGet{}));
      std::cout << "daemon " << w.daemon_id.value << "  spaces "
                << ws.spaces.size() << "  tabs " << ws.tabs.size()
                << "  terminals " << w.terminals.size() << "  buffers "
                << w.buffers.size() << "  layout rev " << w.layout.layout_rev
                << '\n';
    } else if (cmd == "buf-list") {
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
    } else if (cmd == "space") {
      if (i >= argc)
        usage();
      std::string sub = argv[i++];
      if (sub == "ls") {
        auto ws = std::get<WorkspaceState>(call(WorkspaceGet{}));
        for (const auto &sp : ws.spaces) {
          std::cout << sp.space_id.value << "\t" << sp.name << "\t" << sp.cwd
                    << "\ttabs=" << sp.tab_order.size()
                    << (sp.space_id == ws.active_space_id ? "\t*" : "") << '\n';
        }
      } else if (sub == "new") {
        if (i >= argc)
          throw std::runtime_error("space new requires <name>");
        SpaceCreate req;
        req.name = argv[i++];
        req.cwd = std::filesystem::current_path().string();
        while (i < argc) {
          std::string a = argv[i++];
          if (a == "--cwd" && i < argc)
            req.cwd = argv[i++];
          else if (a == "--label" && i < argc) {
            std::string kv = argv[i++];
            auto eq = kv.find('=');
            req.labels.push_back(
                {kv.substr(0, eq), eq == kv.npos ? "" : kv.substr(eq + 1)});
          } else
            throw std::runtime_error("unknown option: " + a);
        }
        auto sp = std::get<SpaceState>(call(req));
        std::cout << sp.space_id.value << '\n';
      } else if (sub == "rm") {
        if (i >= argc)
          throw std::runtime_error("space rm requires <id>");
        call(SpaceDelete{{std::stoull(argv[i++])}});
      } else {
        usage();
      }
    } else if (cmd == "tab") {
      if (i >= argc)
        usage();
      std::string sub = argv[i++];
      if (sub == "ls") {
        uint64_t filter_space = 0;
        while (i < argc) {
          std::string a = argv[i++];
          if (a == "--space" && i < argc)
            filter_space = std::stoull(argv[i++]);
          else
            throw std::runtime_error("unknown option: " + a);
        }
        auto ws = std::get<WorkspaceState>(call(WorkspaceGet{}));
        for (const auto &t : ws.tabs) {
          if (filter_space && t.space_id.value != filter_space)
            continue;
          std::cout << t.tab_id.value << "\tspace=" << t.space_id.value << "\t"
                    << t.title << "\tnodes=" << t.nodes.size() << '\n';
        }
      } else if (sub == "new") {
        SpaceId sid{};
        std::string title = "Shell", cwd = std::filesystem::current_path().string();
        std::vector<std::string> cmd_argv;
        while (i < argc) {
          std::string a = argv[i++];
          if (a == "--space" && i < argc)
            sid.value = std::stoull(argv[i++]);
          else if (a == "--title" && i < argc)
            title = argv[i++];
          else if (a == "--cwd" && i < argc)
            cwd = argv[i++];
          else if (a == "--cmd") {
            while (i < argc)
              cmd_argv.emplace_back(argv[i++]);
          } else
            throw std::runtime_error("unknown option: " + a);
        }
        auto ws = std::get<WorkspaceState>(call(WorkspaceGet{}));
        if (!sid.value) {
          if (ws.active_space_id.value)
            sid = ws.active_space_id;
          else if (!ws.spaces.empty())
            sid = ws.spaces.front().space_id;
          else
            sid = std::get<SpaceState>(call(SpaceCreate{"default", cwd, {}, ""}))
                      .space_id;
        }
        auto term_id =
            std::get<TerminalCreated>(call(TerminalCreate{80, 24, cwd, cmd_argv}))
                .session_id;
        SplitNode leaf;
        leaf.kind = PaneKind::Terminal;
        leaf.session_id = term_id;
        leaf.keep = KeepSpec{true, "shell", cwd, cmd_argv, "", ""};
        auto tab =
            std::get<TabState>(call(TabCreate{sid, title, false, {leaf}, {}, ""}));
        call(TabSelect{sid, tab.tab_id});
        std::cout << tab.tab_id.value << '\n';
      } else if (sub == "close") {
        if (i >= argc)
          throw std::runtime_error("tab close requires <id>");
        call(TabClose{{std::stoull(argv[i++])}});
      } else {
        usage();
      }
    } else if (cmd == "run") {
      SpaceId sid{};
      std::string cwd = std::filesystem::current_path().string();
      std::string title;
      std::vector<Label> labels;
      bool keep = false, bg = false;
      std::vector<std::string> cmd_argv;
      while (i < argc) {
        std::string a = argv[i];
        if (a == "--") {
          ++i;
          while (i < argc)
            cmd_argv.emplace_back(argv[i++]);
          break;
        } else if (a == "--space" && i + 1 < argc) {
          sid.value = std::stoull(argv[i + 1]);
          i += 2;
        } else if (a == "--cwd" && i + 1 < argc) {
          cwd = argv[i + 1];
          i += 2;
        } else if (a == "--title" && i + 1 < argc) {
          title = argv[i + 1];
          i += 2;
        } else if (a == "--label" && i + 1 < argc) {
          std::string kv = argv[i + 1];
          auto eq = kv.find('=');
          labels.push_back(
              {kv.substr(0, eq), eq == kv.npos ? "" : kv.substr(eq + 1)});
          i += 2;
        } else if (a == "--keep") {
          keep = true;
          ++i;
        } else if (a == "--bg") {
          bg = true;
          ++i;
        } else {
          while (i < argc)
            cmd_argv.emplace_back(argv[i++]);
          break;
        }
      }
      if (cmd_argv.empty())
        throw std::runtime_error("run requires <cmd...>");
      if (title.empty())
        title = std::filesystem::path(cmd_argv.front()).filename().string();
      auto term_id =
          std::get<TerminalCreated>(call(TerminalCreate{80, 24, cwd, cmd_argv}))
              .session_id;
      auto ws = std::get<WorkspaceState>(call(WorkspaceGet{}));
      if (!sid.value) {
        if (ws.active_space_id.value)
          sid = ws.active_space_id;
        else if (!ws.spaces.empty())
          sid = ws.spaces.front().space_id;
      }
      if (sid.value) {
        SplitNode leaf;
        leaf.kind = PaneKind::Terminal;
        leaf.session_id = term_id;
        leaf.keep = KeepSpec{keep, title, cwd, cmd_argv, "", ""};
        auto tab = std::get<TabState>(
            call(TabCreate{sid, title, false, {leaf}, labels, ""}));
        if (!bg)
          call(TabSelect{sid, tab.tab_id});
      }
      std::cout << term_id.value << '\n';
    } else if (cmd == "read") {
      if (i >= argc)
        throw std::runtime_error("read requires <session_id>");
      SessionId sid{std::stoull(argv[i++])};
      uint32_t lines = 0;
      while (i < argc) {
        std::string a = argv[i++];
        if (a == "--lines" && i < argc)
          lines = uint32_t(std::stoul(argv[i++]));
        else
          throw std::runtime_error("unknown option: " + a);
      }
      auto screen = std::get<TerminalFrame>(call(TerminalAttach{sid, {}}));
      if (lines > 0) {
        auto count =
            std::get<ScrollbackRows>(call(TerminalScrollbackRead{sid, 0, 1}))
                .total;
        uint32_t n = uint32_t(std::min<uint64_t>(lines, count));
        if (n > 0) {
          auto hist = std::get<ScrollbackRows>(
              call(TerminalScrollbackRead{sid, uint32_t(count - n), n}));
          for (const auto &r : hist.rows)
            std::cout << row_plain(r) << '\n';
        }
      }
      for (const auto &r : screen.changed)
        std::cout << row_plain(r) << '\n';
    } else if (cmd == "send") {
      if (i + 1 >= argc)
        throw std::runtime_error("send requires <session_id> <text>");
      SessionId sid{std::stoull(argv[i++])};
      std::string text;
      while (i < argc) {
        if (!text.empty())
          text += ' ';
        text += argv[i++];
      }
      call(TerminalInputBytes{sid, text});
    } else if (cmd == "interrupt") {
      if (i >= argc)
        throw std::runtime_error("interrupt requires <session_id>");
      SessionId sid{std::stoull(argv[i++])};
      call(TerminalInputBytes{sid, "\x03"});
    } else if (cmd == "register-session") {
      if (i >= argc)
        throw std::runtime_error("register-session requires <session_id>");
      TerminalSessionRegister req;
      req.session_id.value = std::stoull(argv[i++]);
      while (i < argc) {
        std::string a = argv[i++];
        if (a == "--harness" && i < argc)
          req.harness = argv[i++];
        else if (a == "--external-id" && i < argc)
          req.external_session_id = argv[i++];
        else if (a == "--cwd" && i < argc)
          req.cwd = argv[i++];
        else
          throw std::runtime_error("unknown option: " + a);
      }
      if (req.harness.empty() || req.external_session_id.empty())
        throw std::runtime_error(
            "register-session requires --harness and --external-id");
      call(req);
    } else {
      usage();
    }
    return 0;
  } catch (const std::exception &e) {
    std::cerr << "side2ctl: " << e.what() << '\n';
    return 1;
  }
}
