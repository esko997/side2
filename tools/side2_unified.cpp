#include <filesystem>
#include <iostream>
#include <string>
#include <string_view>
#include <vector>

namespace side2 {
int side2_hold_main(int argc, char **argv);
}
int side2_daemon_main(int argc, char **argv);
int side2_ctl_main(int argc, char **argv);
#ifdef SIDE2_BUILD_CLIENT
int side2_client_main(int argc, char **argv);
#endif

namespace {
void print_help() {
  std::cout
      << "SIDE2 — unified daemon, CLI, and GUI binary\n\n"
      << "Usage:\n"
      << "  side2d [daemon] [opts...]        Run headless daemon (default)\n"
      << "  side2d hold [opts...] -- <cmd>   Run detached terminal holder\n"
      << "  side2d ui [launch] [--gui] ...   Launch Vulkan desktop client\n"
      << "  side2d ctl <subcmd> ...          Run CLI / MCP / SSH bridge\n"
      << "  side2d connect | mcp | status | space | tab | run | read | send | "
         "interrupt | register-session | ws-serve\n\n"
      << "Symlink aliases:\n"
      << "  side2 [opts...]                  Launches GUI client directly\n"
      << "  side2ctl <subcmd> ...            Runs CLI directly\n";
}

bool is_ctl_subcmd(std::string_view s) {
  return s == "connect" || s == "mcp" || s == "status" || s == "space" ||
         s == "tab" || s == "run" || s == "read" || s == "send" ||
         s == "interrupt" || s == "register-session" || s == "report-agent" ||
         s == "wait" || s == "hook-install" || s == "mcp-install" ||
         s == "term-list" || s == "term-new" || s == "buf-list" ||
         s == "buf-open" || s == "ws-serve";
}
} // namespace

int main(int argc, char **argv) {
  std::string prog =
      argc > 0 ? std::filesystem::path(argv[0]).filename().string() : "side2d";
#ifdef SIDE2_BUILD_CLIENT
  if (prog == "side2")
    return side2_client_main(argc, argv);
#endif
  if (prog == "side2ctl")
    return side2_ctl_main(argc, argv);

  if (argc < 2)
    return side2_daemon_main(argc, argv);

  std::string_view cmd = argv[1];
  if (cmd == "--help" || cmd == "-h" || cmd == "help") {
    print_help();
    return 0;
  }
  if (cmd == "hold") {
    std::vector<char *> fwd;
    fwd.push_back(argv[0]);
    for (int i = 2; i < argc; ++i)
      fwd.push_back(argv[i]);
    return side2::side2_hold_main(int(fwd.size()), fwd.data());
  }
  if (cmd == "daemon") {
    std::vector<char *> fwd;
    fwd.push_back(argv[0]);
    for (int i = 2; i < argc; ++i)
      fwd.push_back(argv[i]);
    return side2_daemon_main(int(fwd.size()), fwd.data());
  }
  if (cmd == "ctl") {
    std::vector<char *> fwd;
    fwd.push_back(argv[0]);
    for (int i = 2; i < argc; ++i)
      fwd.push_back(argv[i]);
    return side2_ctl_main(int(fwd.size()), fwd.data());
  }
  if (is_ctl_subcmd(cmd)) {
    return side2_ctl_main(argc, argv);
  }
  if (cmd == "ui") {
#ifndef SIDE2_BUILD_CLIENT
    std::cerr << "side2d: built without GUI client support\n";
    return 1;
#else
    std::vector<char *> fwd;
    fwd.push_back(argv[0]);
    int i = 2;
    if (i < argc && std::string_view(argv[i]) == "launch")
      ++i;
    for (; i < argc; ++i) {
      std::string_view a = argv[i];
      if (a == "--gui")
        continue;
      if (a == "--tui") {
        std::cerr << "side2d: --tui frontend is planned for a future pass; use "
                     "--gui for now\n";
        return 1;
      }
      fwd.push_back(argv[i]);
    }
    return side2_client_main(int(fwd.size()), fwd.data());
#endif
  }

  // Default: daemon flags like --socket, --state-dir, etc.
  return side2_daemon_main(argc, argv);
}
