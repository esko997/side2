#pragma once
#include "shared/io.hpp"
#include <map>
#include <set>
namespace side2 {
class Watcher {
  std::map<int, std::string> dirs;
  std::map<std::string, std::string> observed;

public:
  Fd fd;
  Watcher();
  bool tracks(const std::string &path) const { return observed.contains(path); }
  void track(const std::string &, const std::string &disk);
  void forget(const std::string &);
  std::set<std::string> changes();
  bool changed(const std::string &, const std::string &);
};
std::vector<DiffHunk> line_diff(std::string_view before,
                                std::string_view after);
} // namespace side2
