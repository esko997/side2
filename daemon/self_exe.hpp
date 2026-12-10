#pragma once
#include <string>
#include <string_view>
#include <system_error>
#include <filesystem>
#include <unistd.h>

namespace side2 {

// Resolve the executable to re-exec for helper processes (`side2d hold`).
//
// When dist/side2d is replaced in place (`mv -f new side2d`) while the daemon
// keeps running, readlink("/proc/self/exe") returns "<path> (deleted)". Exec'ing
// that literal path fails, so new terminals time out waiting for the holder
// socket. Strip the suffix when the clean path is executable (that is the
// freshly installed binary, which is what we want new holders to run);
// otherwise fall back to "/proc/self/exe", which still execs the old inode.
inline std::string resolve_self_exe(std::string link) {
  constexpr std::string_view deleted = " (deleted)";
  if (link.size() > deleted.size() &&
      std::string_view(link).substr(link.size() - deleted.size()) == deleted) {
    std::string clean = link.substr(0, link.size() - deleted.size());
    if (access(clean.c_str(), X_OK) == 0)
      return clean;
    return "/proc/self/exe";
  }
  if (link.empty())
    return "/proc/self/exe";
  return link;
}

inline std::string self_exe_path() {
  std::error_code ec;
  auto link = std::filesystem::read_symlink("/proc/self/exe", ec);
  if (ec)
    return "/proc/self/exe";
  return resolve_self_exe(link.string());
}

} // namespace side2
