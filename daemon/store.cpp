#include "daemon/store.hpp"
#include <algorithm>
#include <fcntl.h>
#include <filesystem>
#include <fstream>
#include <functional>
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
  auto journal =
      Fd(::open((dir + "/buffers.journal").c_str(),
                O_CREAT | O_RDWR | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0600));
  sys_check(journal.fd >= 0, "open journal");
  sync_directory(dir);
  recover(journal.fd);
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
  Fd journal(::open((dir + "/buffers.journal").c_str(),
                    O_WRONLY | O_APPEND | O_CLOEXEC | O_NOFOLLOW));
  sys_check(journal.fd >= 0, "open journal for append");
  off_t start = lseek(journal.fd, 0, SEEK_END);
  sys_check(start >= 0, "seek journal");
  try {
    write_all(journal.fd, bytes);
    sys_check(fdatasync(journal.fd) == 0, "sync journal");
  } catch (...) {
    if (ftruncate(journal.fd, start) || fdatasync(journal.fd))
      std::terminate();
    throw;
  }
}
void Store::compact() {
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
} // namespace side2
