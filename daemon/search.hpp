#pragma once
#include "daemon/store.hpp"
#include <chrono>
namespace side2 {
class Search {
  std::string root;
  std::vector<std::string> files;
  std::chrono::steady_clock::time_point indexed;
  void index(const std::string &);

public:
  WorkspaceSearchResult run(const WorkspaceSearch &, const Store &,
                            const std::vector<TerminalSummary> &);
};
} // namespace side2

namespace side2 {
std::optional<std::string> capture_command(const char *const argv[],
                                           unsigned line_limit);
}
