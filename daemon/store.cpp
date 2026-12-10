#include "daemon/store.hpp"
#include <algorithm>
#include <chrono>
#include <fcntl.h>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iostream>
#include <sys/stat.h>

namespace side2 {
namespace fs = std::filesystem;
namespace {
constexpr size_t text_limit = 8 * 1024 * 1024;
void write_all(int fd, std::span<const uint8_t> b) {
  while (!b.empty()) {
    auto n = write(fd, b.data(), b.size());
    if (n < 0 && errno == EINTR)
      continue;
    sys_check(n > 0, "write");
    b = b.subspan(n);
  }
}
std::string checked_path(const std::string &p) {
  if (p.empty() || p.size() > 4096 || p.find('\0') != p.npos || !valid_utf8(p))
    throw Problem(ErrorCode::Invalid, "invalid path");
  return fs::weakly_canonical(fs::absolute(p)).string();
}
void sync_directory(const fs::path &p) {
  Fd d(::open(p.c_str(), O_DIRECTORY | O_RDONLY | O_CLOEXEC));
  sys_check(d.fd >= 0, "open directory");
  sys_check(fsync(d.fd) == 0, "fsync directory");
}
void atomic_file(const fs::path &target,
                 const std::function<void(int)> &writer) {
  auto temp = (target.parent_path() / ".side2-write-XXXXXX").string();
  Fd f(mkostemp(temp.data(), O_CLOEXEC));
  sys_check(f.fd >= 0, "mkstemp");
  try {
    struct stat s{};
    if (stat(target.c_str(), &s) == 0) {
      if (!S_ISREG(s.st_mode))
        throw Problem(ErrorCode::Invalid, "expected regular file");
      sys_check(fchmod(f.fd, s.st_mode & 0777) == 0, "preserve mode");
    }
    writer(f.fd);
    sys_check(fsync(f.fd) == 0, "fsync temp");
    sys_check(rename(temp.c_str(), target.c_str()) == 0, "rename");
    sync_directory(target.parent_path());
  } catch (...) {
    unlink(temp.c_str());
    throw;
  }
}
std::string read_text(const std::string &path) {
  Fd f(open(path.c_str(), O_RDONLY | O_NONBLOCK | O_CLOEXEC));
  if (f.fd < 0 && errno == ENOENT)
    return {};
  sys_check(f.fd >= 0, "open text");
  struct stat s{};
  sys_check(fstat(f.fd, &s) == 0, "stat text");
  if (!S_ISREG(s.st_mode) || s.st_size > off_t(text_limit))
    throw Problem(ErrorCode::Limit, "expected regular file up to 8 MiB");
  std::string result;
  char buf[16384];
  for (;;) {
    auto n = read(f.fd, buf, sizeof buf);
    if (n == 0)
      break;
    if (n < 0 && errno == EINTR)
      continue;
    sys_check(n > 0, "read text");
    if (result.size() + n > text_limit)
      throw Problem(ErrorCode::Limit, "file grew past limit");
    result.append(buf, n);
  }
  if (!valid_utf8(result))
    throw Problem(ErrorCode::Invalid, "file is not UTF-8");
  return result;
}
bool boundary(std::string_view s, uint64_t i) {
  return i <= s.size() && (i == s.size() || (uint8_t(s[i]) & 0xc0) != 0x80);
}
BufferSnapshot edited(const BufferSnapshot &old, const BufferEdit &edit) {
  if (edit.start_byte > edit.end_byte || !boundary(old.text, edit.start_byte) ||
      !boundary(old.text, edit.end_byte) || !valid_utf8(edit.replacement_utf8))
    throw Problem(ErrorCode::Invalid, "invalid UTF-8 edit range");
  if (old.text.size() - (edit.end_byte - edit.start_byte) +
          edit.replacement_utf8.size() >
      text_limit)
    throw Problem(ErrorCode::Limit, "buffer exceeds 8 MiB");
  auto out = old;
  out.text.replace(edit.start_byte, edit.end_byte - edit.start_byte,
                   edit.replacement_utf8);
  if (!boundary(out.text, edit.new_cursor_byte_offset))
    throw Problem(ErrorCode::Invalid, "invalid cursor offset");
  out.cursor_byte_offset = edit.new_cursor_byte_offset;
  out.buffer_rev.value++;
  out.dirty = old.dirty || out.text != old.text;
  return out;
}
} // namespace
void Store::History::remember(HistoryDelta delta) {
  auto &stack = delta.redo ? redo : undo;
  stack.push_back(std::move(delta));
  // Bound the retained replacement bytes and operation count in each direction.
  size_t bytes = 0;
  for (const auto &entry : stack)
    bytes += entry.replacement.size();
  while (stack.size() > 256 || bytes > text_limit) {
    bytes -= stack.front().replacement.size();
    stack.pop_front();
  }
}
void Store::History::index(std::string_view text) {
  lines = {0};
  for (size_t i = 0; i < text.size(); ++i)
    if (text[i] == '\n')
      lines.push_back(i + 1);
}
void Store::History::splice(const BufferEdit &e) {
  auto first = std::upper_bound(lines.begin(), lines.end(), e.start_byte);
  auto after = std::upper_bound(first, lines.end(), e.end_byte);
  auto suffix = lines.erase(first, after);
  for (auto it = suffix; it != lines.end(); ++it)
    *it = *it - (e.end_byte - e.start_byte) + e.replacement_utf8.size();
  std::vector<size_t> inserted;
  for (size_t i = 0; i < e.replacement_utf8.size(); ++i)
    if (e.replacement_utf8[i] == '\n')
      inserted.push_back(e.start_byte + i + 1);
  lines.insert(suffix, inserted.begin(), inserted.end());
}
void Store::snapshot(BufferSnapshot b) {
  auto [it, fresh] = histories.try_emplace(b.buffer_id);
  auto &h = it->second;
  if (fresh) {
    h.content = b.buffer_rev;
    h.index(b.text);
  }
  if (!b.dirty)
    h.saved = h.content;
  trees[b.buffer_id].open(b);
  buffers.insert_or_assign(b.buffer_id, std::move(b));
}
namespace {
HistoryDelta inverse(const BufferSnapshot &old, const BufferEdit &e,
                     BufferRev content, bool redo) {
  return {old.buffer_id,
          redo,
          content,
          e.start_byte,
          e.start_byte + e.replacement_utf8.size(),
          old.cursor_byte_offset,
          old.text.substr(e.start_byte, e.end_byte - e.start_byte)};
}
} // namespace
std::string Store::disk_text(const std::string &p) { return read_text(p); }
void Store::shift(const BufferEdit &e) {
  auto it = pending.find(e.buffer_id);
  if (it == pending.end())
    return;
  for (auto &proposal : it->second) {
    std::erase_if(proposal.hunks, [&](DiffHunk &h) {
      if (h.start_byte == e.start_byte &&
          (h.start_byte == h.end_byte || e.start_byte == e.end_byte))
        return true;
      if (h.end_byte <= e.start_byte)
        return false;
      if (h.start_byte < e.end_byte)
        return true;
      h.start_byte = h.start_byte - (e.end_byte - e.start_byte) +
                     e.replacement_utf8.size();
      h.end_byte =
          h.end_byte - (e.end_byte - e.start_byte) + e.replacement_utf8.size();
      return false;
    });
  }
  std::erase_if(it->second, [](const auto &p) { return p.hunks.empty(); });
}
ProposalCreated Store::propose(BufferProposeDiff req) {
  const auto &b = get(req.buffer_id);
  if (b.buffer_rev != req.base_rev)
    throw Problem(ErrorCode::RevisionConflict,
                  "proposal requires current buffer revision");
  if (req.hunks.empty() || req.hunks.size() > 256 || req.label.size() > 256 ||
      !valid_utf8(req.label))
    throw Problem(ErrorCode::Invalid, "invalid proposal");
  auto &list = pending[req.buffer_id];
  size_t bytes = 0;
  for (auto &p : list)
    for (auto &h : p.hunks)
      bytes += h.replacement_utf8.size();
  uint64_t previous = 0, start = 0;
  uint32_t index = 0;
  for (auto &h : req.hunks) {
    if (h.start_byte > h.end_byte ||
        (index && (h.start_byte < previous || h.start_byte == start)) ||
        !boundary(b.text, h.start_byte) || !boundary(b.text, h.end_byte) ||
        !valid_utf8(h.replacement_utf8))
      throw Problem(ErrorCode::Invalid, "invalid or overlapping hunk");
    start = h.start_byte;
    previous = h.end_byte;
    h.index = index++;
    bytes += h.replacement_utf8.size();
  }
  if (list.size() >= 32 || bytes > text_limit)
    throw Problem(ErrorCode::Limit, "proposal budget exceeded");
  list.push_back({next_proposal++, std::move(req.label), std::move(req.hunks)});
  return list.back();
}
ProposalListing Store::listing(BufferId id) const {
  get(id);
  auto i = pending.find(id);
  return {id, i == pending.end() ? std::vector<ProposalCreated>{} : i->second};
}
void Store::clear_disk_proposals(BufferId id) {
  std::erase_if(pending[id], [](auto &p) { return p.label == "disk-change"; });
}
std::optional<BufferUpdated> Store::resolve(const BufferResolveHunk &r) {
  auto &b = get(r.buffer_id);
  auto &list = pending[r.buffer_id];
  for (auto &p : list)
    if (p.proposal_id == r.proposal_id)
      for (auto &h : p.hunks)
        if (h.index == r.hunk_index) {
          std::optional<BufferUpdated> update;
          if (r.accept) {
            BufferEdit e{
                b.buffer_id,        b.buffer_rev,
                h.start_byte,       h.end_byte,
                h.replacement_utf8, h.start_byte + h.replacement_utf8.size()};
            edit(e);
            update = BufferUpdated{b.buffer_id,
                                   b.buffer_rev,
                                   b.dirty,
                                   b.cursor_byte_offset,
                                   e.start_byte,
                                   e.end_byte,
                                   std::move(e.replacement_utf8)};
          }
          // The edit normally removed this hunk through shift. A no-op still
          // resolves.
          for (auto &other : list)
            if (other.proposal_id == r.proposal_id)
              std::erase_if(other.hunks,
                            [&](auto &v) { return v.index == r.hunk_index; });
          std::erase_if(list, [](auto &p) { return p.hunks.empty(); });
          return update;
        }
  throw Problem(ErrorCode::Missing, "hunk already resolved or invalidated");
}
void Store::reload_disk(const DiskReload &r, bool persist) {
  auto &b = get(r.buffer_id);
  auto pos = std::min<size_t>(r.text.size(), b.cursor_byte_offset);
  while (!boundary(r.text, pos))
    --pos;
  BufferEdit e{r.buffer_id, b.buffer_rev, 0, b.text.size(), r.text, pos};
  auto next = edited(b, e);
  next.dirty = false;
  if (persist)
    append(r);
  apply_edit(e, std::move(next));
  auto &h = histories.at(r.buffer_id);
  h.saved = h.content;
}
void Store::apply_edit(const BufferEdit &e, BufferSnapshot next) {
  auto &old = buffers.at(e.buffer_id);
  if (old.text != next.text) {
    auto &h = histories.at(e.buffer_id);
    h.remember(inverse(old, e, h.content, false));
    h.redo.clear();
    h.content = next.buffer_rev;
    shift(e);
    h.splice(e);
    trees.at(e.buffer_id).edit(old, e, next);
  }
  old = std::move(next);
}
const BufferSnapshot &Store::step(BufferId id, BufferRev rev, bool redo,
                                  bool persist) {
  const auto &old = get(id);
  if (old.buffer_rev != rev)
    throw Problem(ErrorCode::RevisionConflict, "buffer revision changed");
  auto &h = histories.at(id);
  auto &stack = redo ? h.redo : h.undo;
  if (stack.empty())
    throw Problem(ErrorCode::Missing,
                  redo ? "Nothing to redo" : "Nothing to undo");
  const auto &d = stack.back();
  BufferEdit edit{id, rev, d.start, d.end, d.replacement, d.cursor};
  auto next = edited(old, edit);
  next.dirty = d.content != h.saved;
  auto back = inverse(old, edit, h.content, !redo);
  if (persist)
    append(redo ? Message(BufferRedo{id, rev}) : Message(BufferUndo{id, rev}));
  h.content = d.content;
  stack.pop_back();
  h.remember(std::move(back));
  shift(edit);
  h.splice(edit);
  trees.at(id).edit(old, edit, next);
  return buffers.at(id) = std::move(next);
}
BufferOffset Store::position(const BufferPosition &req) const {
  const auto &b = get(req.buffer_id);
  const auto &lines = histories.at(req.buffer_id).lines;
  size_t row = std::max<uint64_t>(1, req.line) - 1;
  size_t pos = row < lines.size() ? lines[row] : b.text.size();
  for (uint64_t col = 1;
       col < req.column && pos < b.text.size() && b.text[pos] != '\n'; ++col) {
    ++pos;
    while (pos < b.text.size() && (uint8_t(b.text[pos]) & 192) == 128)
      ++pos;
  }
  return {b.buffer_rev, pos};
}
Store::Store(std::string directory) : dir(std::move(directory)) {
  private_directory(dir);
  lock = lock_file(dir + "/state.lock");
  auto quarantine = [&](const std::string &path, const char *what,
                        const std::string &err) {
    auto ts = std::chrono::duration_cast<std::chrono::seconds>(
                  std::chrono::system_clock::now().time_since_epoch())
                  .count();
    std::string dest = path + ".corrupt-" + std::to_string(ts);
    std::error_code ec;
    std::filesystem::rename(path, dest, ec);
    std::cerr << "side2d: quarantined corrupt " << what << " (" << err
              << ") -> " << dest << "\n";
  };
  open_journal_fd();
  sync_directory(dir);
  try {
    recover(journal_fd.fd);
  } catch (const std::exception &e) {
    journal_fd = Fd{};
    buffers.clear();
    histories.clear();
    trees.clear();
    next_id = 1;
    quarantine(dir + "/buffers.journal", "journal", e.what());
    open_journal_fd();
    sync_directory(dir);
  }
  try {
    std::ifstream file(dir + "/layout", std::ios::binary);
    if (file) {
      uint8_t prefix[4];
      if (!file.read((char *)prefix, 4))
        throw Problem(ErrorCode::Io, "invalid stored layout");
      Bytes data(payload_size(prefix));
      if (!file.read((char *)data.data(), data.size()) || file.peek() != EOF)
        throw Problem(ErrorCode::Io, "truncated stored layout");
      layout_ = std::get<LayoutSnapshot>(decode(data).message);
    }
  } catch (const std::exception &e) {
    layout_ = {};
    quarantine(dir + "/layout", "layout", e.what());
  }
  try {
    std::ifstream ws_file(dir + "/workspace", std::ios::binary);
    if (ws_file) {
      uint8_t prefix[4];
      if (!ws_file.read((char *)prefix, 4))
        throw Problem(ErrorCode::Io, "invalid stored workspace");
      Bytes data(payload_size(prefix));
      if (!ws_file.read((char *)data.data(), data.size()) ||
          ws_file.peek() != EOF)
        throw Problem(ErrorCode::Io, "truncated stored workspace");
      workspace_ = std::get<WorkspaceState>(decode(data).message);
      for (const auto &s : workspace_.spaces)
        next_space = std::max(next_space, s.space_id.value + 1);
      for (const auto &t : workspace_.tabs)
        next_tab = std::max(next_tab, t.tab_id.value + 1);
    }
  } catch (const std::exception &e) {
    workspace_ = {};
    quarantine(dir + "/workspace", "workspace", e.what());
  }
  start_journal_worker();
}
Store::~Store() {
  {
    std::lock_guard g(journal_mu);
    journal_stop = true;
  }
  journal_cv.notify_all();
  if (journal_worker.joinable())
    journal_worker.join();
  if (journal_fd.fd >= 0)
    (void)fdatasync(journal_fd.fd);
}
void Store::open_journal_fd() {
  journal_fd =
      Fd(::open((dir + "/buffers.journal").c_str(),
                O_CREAT | O_RDWR | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0600));
  sys_check(journal_fd.fd >= 0, "open journal");
}
void Store::start_journal_worker() {
  journal_worker = std::thread([this] {
    std::unique_lock g(journal_mu);
    while (!journal_stop) {
      journal_cv.wait(g, [&] { return journal_stop || journal_dirty; });
      if (journal_stop)
        break;
      g.unlock();
      std::this_thread::sleep_for(std::chrono::milliseconds(40));
      g.lock();
      if (journal_dirty && journal_fd.fd >= 0) {
        int fd = journal_fd.fd;
        journal_dirty = false;
        g.unlock();
        (void)fdatasync(fd);
        g.lock();
      }
    }
  });
}
void Store::flush_journal() {
  std::lock_guard g(journal_mu);
  if (journal_fd.fd >= 0) {
    (void)fdatasync(journal_fd.fd);
    journal_dirty = false;
  }
}
void Store::recover(int journal_fd) {
  std::ifstream in(dir + "/buffers.journal", std::ios::binary);
  if (!in)
    throw Problem(ErrorCode::Io, "read journal");
  off_t valid = 0;
  for (;;) {
    uint8_t prefix[4];
    if (!in.read((char *)prefix, 4))
      break;
    uint32_t size = 0;
    try {
      size = payload_size(prefix);
    } catch (const Problem &) {
      bool all_zero = (prefix[0] | prefix[1] | prefix[2] | prefix[3]) == 0;
      int ch = in.peek();
      if (ch == EOF)
        break;
      if (all_zero) {
        while ((ch = in.get()) != EOF) {
          if (ch != 0) {
            all_zero = false;
            break;
          }
        }
        if (all_zero)
          break;
      }
      throw;
    }
    Bytes body(size);
    if (!in.read((char *)body.data(), body.size()))
      break;
    auto msg = decode(body).message;
    if (auto *s = std::get_if<BufferSnapshot>(&msg)) {
      next_id = std::max(next_id, s->buffer_id.value + 1);
      snapshot(std::move(*s));
    } else if (auto *e = std::get_if<BufferEdit>(&msg)) {
      auto &b = buffers.at(e->buffer_id);
      if (b.buffer_rev != e->base_rev)
        throw Problem(ErrorCode::Io, "journal revision mismatch");
      apply_edit(*e, edited(b, *e));
    } else if (auto *u = std::get_if<BufferUndo>(&msg)) {
      step(u->buffer_id, u->base_rev, false, false);
    } else if (auto *r = std::get_if<BufferRedo>(&msg)) {
      step(r->buffer_id, r->base_rev, true, false);
    } else if (auto *meta = std::get_if<HistoryCheckpoint>(&msg)) {
      auto &h = histories.at(meta->buffer_id);
      h.content = meta->content;
      h.saved = meta->saved;
    } else if (auto *delta = std::get_if<HistoryDelta>(&msg)) {
      histories.at(delta->buffer_id).remember(std::move(*delta));
    } else if (auto *r = std::get_if<DiskReload>(&msg)) {
      reload_disk(*r, false);
    } else if (auto *c = std::get_if<BufferClose>(&msg)) {
      buffers.erase(c->buffer_id);
      histories.erase(c->buffer_id);
      trees.erase(c->buffer_id);
    } else
      throw Problem(ErrorCode::Io, "unexpected journal record");
    valid += 4 + body.size();
  }
  if (in.bad())
    throw Problem(ErrorCode::Io, "journal read failure");
  sys_check(ftruncate(journal_fd, valid) == 0, "trim incomplete journal tail");
}
void Store::append(const Message &msg) {
  auto bytes = encode({{}, msg});
  {
    std::lock_guard g(journal_mu);
    off_t start = lseek(journal_fd.fd, 0, SEEK_END);
    sys_check(start >= 0, "seek journal");
    try {
      write_all(journal_fd.fd, bytes);
    } catch (...) {
      if (ftruncate(journal_fd.fd, start))
        std::terminate();
      throw;
    }
    journal_dirty = true;
    journal_bytes_since_compact += bytes.size();
  }
  journal_cv.notify_one();
  if (journal_bytes_since_compact >= 2 * 1024 * 1024)
    compact();
}
void Store::compact() {
  std::lock_guard g(journal_mu);
  atomic_file(dir + "/buffers.journal", [&](int fd) {
    for (auto &[id, b] : buffers) {
      write_all(fd, encode({{}, b}));
      const auto &h = histories.at(id);
      write_all(fd, encode({{}, HistoryCheckpoint{id, h.content, h.saved}}));
      for (auto *stack : {&h.undo, &h.redo})
        for (auto &d : *stack)
          write_all(fd, encode({{}, d}));
    }
  });
  open_journal_fd();
  journal_dirty = false;
  journal_bytes_since_compact = 0;
}
const BufferSnapshot &Store::open_buffer(const std::string &path) {
  auto canonical = path.empty() ? std::string{} : checked_path(path);
  if (!canonical.empty())
    for (auto &[id, b] : buffers)
      if (b.path == canonical)
        return b;
  if (buffers.size() >= 256)
    throw Problem(ErrorCode::Limit, "too many buffers");
  BufferSnapshot b{
      {next_id++}, canonical, canonical.empty() ? "" : read_text(canonical),
      {1},         false,     0};
  append(b);
  auto id = b.buffer_id;
  snapshot(std::move(b));
  return get(id);
}
const BufferSnapshot &Store::get(BufferId id) const {
  auto it = buffers.find(id);
  if (it == buffers.end())
    throw Problem(ErrorCode::Missing, "unknown buffer");
  return it->second;
}
std::vector<BufferSummary> Store::list() const {
  std::vector<BufferSummary> out;
  for (auto &[id, b] : buffers)
    out.push_back({id, b.path, b.buffer_rev, b.dirty});
  return out;
}
BufferEditResult Store::edit(const BufferEdit &e) {
  auto &old = get(e.buffer_id);
  if (old.buffer_rev != e.base_rev)
    return {false, old.buffer_rev, ErrorCode::RevisionConflict};
  auto b = edited(old, e);
  append(e);
  auto rev = b.buffer_rev;
  apply_edit(e, std::move(b));
  return {true, rev};
}
BufferOffset Store::set_cursor(const BufferSetCursor &req) {
  auto it = buffers.find(req.buffer_id);
  if (it == buffers.end())
    throw Problem(ErrorCode::Missing, "unknown buffer");
  auto &b = it->second;
  uint64_t pos = std::min<uint64_t>(req.cursor_byte_offset, b.text.size());
  while (pos > 0 && !boundary(b.text, pos))
    --pos;
  b.cursor_byte_offset = pos;
  return {b.buffer_rev, pos};
}
const BufferSnapshot &Store::save(const BufferSave &req) {
  auto b = get(req.buffer_id);
  auto path = checked_path(req.path.empty() ? b.path : req.path);
  for (auto &[id, other] : buffers)
    if (id != b.buffer_id && other.path == path)
      throw Problem(ErrorCode::Invalid, "path open in another buffer");
  atomic_file(path, [&](int fd) {
    write_all(fd, {(const uint8_t *)b.text.data(), b.text.size()});
  });
  b.path = path;
  b.dirty = false;
  ++b.buffer_rev.value;
  append(b);
  snapshot(std::move(b));
  compact();
  return get(req.buffer_id);
}
void Store::close_buffer(BufferId id) {
  get(id);
  append(BufferClose{id});
  buffers.erase(id);
  pending.erase(id);
  histories.erase(id);
  trees.erase(id);
}
void Store::layout_set(const std::string &blob) {
  if (blob.size() > 1024 * 1024 || !valid_utf8(blob))
    throw Problem(ErrorCode::Invalid, "expected UTF-8 layout up to 1 MiB");
  LayoutSnapshot next{layout_.layout_rev + 1, blob};
  auto bytes = encode({{}, next});
  atomic_file(dir + "/layout", [&](int fd) { write_all(fd, bytes); });
  layout_ = std::move(next);
}
namespace {
void check_labels(const std::vector<Label> &labels) {
  if (labels.size() > 64)
    throw Problem(ErrorCode::Limit, "too many labels");
  for (const auto &l : labels) {
    if (l.key.empty() || l.key.size() > 128 || l.value.size() > 1024 ||
        !valid_utf8(l.key) || !valid_utf8(l.value))
      throw Problem(ErrorCode::Invalid, "invalid label");
  }
}
void check_nodes(const std::vector<SplitNode> &nodes) {
  if (nodes.empty() || nodes.size() > 64)
    throw Problem(ErrorCode::Invalid, "tab must contain 1..64 layout nodes");
  for (size_t i = 0; i < nodes.size(); ++i) {
    const auto &n = nodes[i];
    if (n.is_split) {
      if (n.first >= nodes.size() || n.second >= nodes.size() ||
          n.first == i || n.second == i || n.first == n.second ||
          n.ratio_milli < 50 || n.ratio_milli > 950)
        throw Problem(ErrorCode::Invalid, "invalid split node");
    } else {
      if (!valid_utf8(n.pane_name) || !valid_utf8(n.keep.template_name) ||
          !valid_utf8(n.keep.cwd) || !valid_utf8(n.keep.harness) ||
          !valid_utf8(n.keep.external_session_id))
        throw Problem(ErrorCode::Invalid, "invalid leaf metadata");
    }
  }
}
void check_meta(const std::string &meta) {
  if (meta.size() > 65536 || !valid_utf8(meta))
    throw Problem(ErrorCode::Invalid, "invalid UTF-8 metadata");
}
} // namespace
void Store::save_workspace() {
  ++workspace_.workspace_rev;
  auto bytes = encode({{}, workspace_});
  atomic_file(dir + "/workspace", [&](int fd) { write_all(fd, bytes); });
}
SpaceState Store::space_create(const SpaceCreate &req) {
  if (req.name.empty() || req.name.size() > 256 || !valid_utf8(req.name) ||
      req.cwd.size() > 4096 || !valid_utf8(req.cwd))
    throw Problem(ErrorCode::Invalid, "invalid space name or cwd");
  if (workspace_.spaces.size() >= 64)
    throw Problem(ErrorCode::Limit, "too many spaces");
  check_labels(req.labels);
  check_meta(req.meta_json);
  SpaceState s{{next_space++}, req.name, req.cwd, {}, {}, req.labels,
               req.meta_json};
  workspace_.spaces.push_back(s);
  if (!workspace_.active_space_id.value)
    workspace_.active_space_id = s.space_id;
  save_workspace();
  return s;
}
SpaceState Store::space_update(const SpaceUpdate &req) {
  if (req.name.empty() || req.name.size() > 256 || !valid_utf8(req.name) ||
      req.cwd.size() > 4096 || !valid_utf8(req.cwd))
    throw Problem(ErrorCode::Invalid, "invalid space update");
  check_labels(req.labels);
  check_meta(req.meta_json);
  for (auto &s : workspace_.spaces) {
    if (s.space_id == req.space_id) {
      s.name = req.name;
      s.cwd = req.cwd;
      if (req.active_tab_id.value)
        s.active_tab_id = req.active_tab_id;
      s.labels = req.labels;
      s.meta_json = req.meta_json;
      auto copy = s;
      save_workspace();
      return copy;
    }
  }
  throw Problem(ErrorCode::Missing, "unknown space");
}
void Store::space_delete(SpaceId id) {
  auto it = std::find_if(workspace_.spaces.begin(), workspace_.spaces.end(),
                         [&](const auto &s) { return s.space_id == id; });
  if (it == workspace_.spaces.end())
    throw Problem(ErrorCode::Missing, "unknown space");
  workspace_.spaces.erase(it);
  std::erase_if(workspace_.tabs,
                [&](const auto &t) { return t.space_id == id; });
  if (workspace_.active_space_id == id)
    workspace_.active_space_id =
        workspace_.spaces.empty() ? SpaceId{} : workspace_.spaces.front().space_id;
  save_workspace();
}
const WorkspaceState &Store::space_select(SpaceId id) {
  auto it = std::find_if(workspace_.spaces.begin(), workspace_.spaces.end(),
                         [&](const auto &s) { return s.space_id == id; });
  if (it == workspace_.spaces.end())
    throw Problem(ErrorCode::Missing, "unknown space");
  workspace_.active_space_id = id;
  save_workspace();
  return workspace_;
}
TabState Store::tab_create(const TabCreate &req) {
  if (req.title.empty() || req.title.size() > 256 || !valid_utf8(req.title))
    throw Problem(ErrorCode::Invalid, "invalid tab title");
  if (workspace_.tabs.size() >= 512)
    throw Problem(ErrorCode::Limit, "too many tabs");
  check_nodes(req.nodes);
  check_labels(req.labels);
  check_meta(req.meta_json);
  SpaceState *space = nullptr;
  for (auto &s : workspace_.spaces)
    if (s.space_id == req.space_id)
      space = &s;
  if (!space)
    throw Problem(ErrorCode::Missing, "unknown space");
  uint32_t leaf = 0;
  for (uint32_t i = 0; i < req.nodes.size(); ++i)
    if (!req.nodes[i].is_split) {
      leaf = i;
      break;
    }
  TabState t{{next_tab++}, req.space_id, req.title, req.pinned, leaf,
             req.nodes,    req.labels,   req.meta_json};
  workspace_.tabs.push_back(t);
  space->tab_order.push_back(t.tab_id);
  space->active_tab_id = t.tab_id;
  workspace_.active_space_id = space->space_id;
  save_workspace();
  return t;
}
TabState Store::tab_update(const TabUpdate &req) {
  if (req.title.empty() || req.title.size() > 256 || !valid_utf8(req.title))
    throw Problem(ErrorCode::Invalid, "invalid tab title");
  check_nodes(req.nodes);
  check_labels(req.labels);
  check_meta(req.meta_json);
  for (auto &t : workspace_.tabs) {
    if (t.tab_id == req.tab_id) {
      t.title = req.title;
      t.pinned = req.pinned;
      t.active_leaf =
          req.active_leaf < req.nodes.size() ? req.active_leaf : 0;
      t.nodes = req.nodes;
      t.labels = req.labels;
      t.meta_json = req.meta_json;
      auto copy = t;
      save_workspace();
      return copy;
    }
  }
  throw Problem(ErrorCode::Missing, "unknown tab");
}
SpaceState Store::tab_reorder(const TabReorder &req) {
  for (auto &s : workspace_.spaces) {
    if (s.space_id == req.space_id) {
      if (req.tab_order.size() != s.tab_order.size())
        throw Problem(ErrorCode::Invalid, "tab order size mismatch");
      auto a = s.tab_order, b = req.tab_order;
      std::sort(a.begin(), a.end());
      std::sort(b.begin(), b.end());
      if (a != b)
        throw Problem(ErrorCode::Invalid, "tab order must be a permutation");
      s.tab_order = req.tab_order;
      auto copy = s;
      save_workspace();
      return copy;
    }
  }
  throw Problem(ErrorCode::Missing, "unknown space");
}
void Store::tab_close(TabId id) {
  auto it = std::find_if(workspace_.tabs.begin(), workspace_.tabs.end(),
                         [&](const auto &t) { return t.tab_id == id; });
  if (it == workspace_.tabs.end())
    throw Problem(ErrorCode::Missing, "unknown tab");
  auto sid = it->space_id;
  workspace_.tabs.erase(it);
  for (auto &s : workspace_.spaces) {
    if (s.space_id == sid) {
      auto pos = std::find(s.tab_order.begin(), s.tab_order.end(), id);
      size_t idx = pos == s.tab_order.end() ? 0 : size_t(pos - s.tab_order.begin());
      if (pos != s.tab_order.end())
        s.tab_order.erase(pos);
      if (s.active_tab_id == id) {
        if (s.tab_order.empty())
          s.active_tab_id = {};
        else
          s.active_tab_id = s.tab_order[std::min(idx, s.tab_order.size() - 1)];
      }
      break;
    }
  }
  save_workspace();
}
SpaceState Store::tab_select(const TabSelect &req) {
  SpaceState *space = nullptr;
  for (auto &s : workspace_.spaces)
    if (s.space_id == req.space_id)
      space = &s;
  if (!space)
    throw Problem(ErrorCode::Missing, "unknown space");
  if (std::find(space->tab_order.begin(), space->tab_order.end(), req.tab_id) ==
      space->tab_order.end())
    throw Problem(ErrorCode::Missing, "tab not in space");
  space->active_tab_id = req.tab_id;
  workspace_.active_space_id = space->space_id;
  auto copy = *space;
  save_workspace();
  return copy;
}
bool Store::register_terminal_session(const TerminalSessionRegister &req) {
  if (!valid_utf8(req.harness) || !valid_utf8(req.external_session_id) ||
      !valid_utf8(req.cwd) || req.harness.size() > 64 ||
      req.external_session_id.size() > 256 || req.cwd.size() > 4096)
    throw Problem(ErrorCode::Invalid, "invalid session registration");
  bool updated = false;
  for (auto &t : workspace_.tabs) {
    for (auto &n : t.nodes) {
      if (!n.is_split && n.kind == PaneKind::Terminal &&
          n.session_id == req.session_id) {
        n.keep.harness = req.harness;
        n.keep.external_session_id = req.external_session_id;
        if (!req.cwd.empty())
          n.keep.cwd = req.cwd;
        updated = true;
      }
    }
  }
  if (updated)
    save_workspace();
  return updated;
}
} // namespace side2
