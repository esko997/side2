#include "daemon/watcher.hpp"
#include <algorithm>
#include <filesystem>
#include <sys/inotify.h>
namespace side2 {
namespace fs = std::filesystem;
Watcher::Watcher() : fd(inotify_init1(IN_CLOEXEC | IN_NONBLOCK)) {
  sys_check(fd.fd >= 0, "inotify");
}
void Watcher::track(const std::string &path, const std::string &disk) {
  if (path.empty())
    return;
  auto dir = fs::path(path).parent_path().string();
  int wd = inotify_add_watch(fd.fd, dir.c_str(), IN_CLOSE_WRITE | IN_MOVED_TO);
  if (wd < 0)
    throw Problem(ErrorCode::Io, "cannot watch " + dir);
  dirs[wd] = dir;
  observed[path] = disk;
}
void Watcher::forget(const std::string &path) {
  observed.erase(path);
  auto dir = fs::path(path).parent_path();
  for (auto &[p, _] : observed)
    if (fs::path(p).parent_path() == dir)
      return;
  for (auto it = dirs.begin(); it != dirs.end(); ++it)
    if (it->second == dir) {
      inotify_rm_watch(fd.fd, it->first);
      dirs.erase(it);
      break;
    }
}
bool Watcher::changed(const std::string &path, const std::string &value) {
  auto it = observed.find(path);
  if (it == observed.end() || it->second == value)
    return false;
  it->second = value;
  return true;
}
std::set<std::string> Watcher::changes() {
  std::set<std::string> out;
  alignas(inotify_event) char data[16384];
  for (int batch = 0; batch < 8; ++batch) {
    auto n = read(fd.fd, data, sizeof data);
    if (n <= 0)
      break;
    for (size_t off = 0; off < size_t(n);) {
      auto &e = *reinterpret_cast<inotify_event *>(data + off);
      off += sizeof(e) + e.len;
      if (e.mask & IN_Q_OVERFLOW) {
        for (auto &[p, _] : observed)
          out.insert(p);
        continue;
      }
      if (!e.len || !dirs.contains(e.wd))
        continue;
      auto path = (fs::path(dirs.at(e.wd)) / e.name).string();
      if (observed.contains(path))
        out.insert(path);
    }
  }
  return out;
}
std::vector<DiffHunk> line_diff(std::string_view before,
                                std::string_view after) {
  auto lines = [](std::string_view s) {
    std::vector<size_t> starts{0};
    for (size_t i = 0; i < s.size(); ++i)
      if (s[i] == '\n')
        starts.push_back(i + 1);
    if (starts.back() != s.size())
      starts.push_back(s.size());
    return starts;
  };
  auto a = lines(before), b = lines(after);
  auto same = [&](size_t i, size_t j) {
    return before.substr(a[i], a[i + 1] - a[i]) ==
           after.substr(b[j], b[j + 1] - b[j]);
  };
  size_t first = 0, n = a.size() - 1, m = b.size() - 1;
  while (first < n && first < m && same(first, first))
    ++first;
  while (n > first && m > first && same(n - 1, m - 1)) {
    --n;
    --m;
  }
  std::vector<DiffHunk> out;
  auto add = [&](size_t i, size_t j, size_t x, size_t y) {
    out.push_back({a[i], a[x], std::string(after.substr(b[j], b[y] - b[j])),
                   uint32_t(out.size())});
  };
  if (first == n && first == m)
    return out;
  if ((n - first + 1) * (m - first + 1) > 1000000) {
    add(first, first, n, m);
    return out;
  }
  size_t width = m - first + 1;
  std::vector<uint32_t> dp((n - first + 1) * width);
  auto at = [&](size_t i, size_t j) -> uint32_t & {
    return dp[(i - first) * width + j - first];
  };
  for (size_t i = n; i-- > first;)
    for (size_t j = m; j-- > first;)
      at(i, j) = same(i, j) ? 1 + at(i + 1, j + 1)
                            : std::max(at(i + 1, j), at(i, j + 1));
  size_t i = first, j = first;
  while (i < n || j < m) {
    if (i < n && j < m && same(i, j)) {
      ++i;
      ++j;
      continue;
    }
    auto x = i, y = j;
    do {
      if (j == m || (i < n && at(i + 1, j) >= at(i, j + 1)))
        ++i;
      else
        ++j;
    } while ((i < n || j < m) && !(i < n && j < m && same(i, j)));
    add(x, y, i, j);
    if (out.size() == 255 && (i < n || j < m)) {
      add(i, j, n, m);
      break;
    }
  }
  return out;
}
} // namespace side2
