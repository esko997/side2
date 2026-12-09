#include "client/workspace.hpp"
#include <algorithm>
#include <sys/socket.h>
namespace side2::ui {
Workspace::Workspace(const std::string &path, std::function<void()> wake)
    : socket(connect_local(path)), wake_ui(std::move(wake)) {
  send_packet(socket.fd, {{++serial}, Hello{protocol_version, "side2"}});
  auto p = receive_packet(socket.fd);
  if (p.request_id.value != serial ||
      !std::holds_alternative<Welcome>(p.message))
    throw std::runtime_error("daemon rejected handshake");
  welcome = std::get<Welcome>(std::move(p.message));
  layout = welcome.layout;
  reader = std::thread(&Workspace::read_loop, this);
}
Workspace::~Workspace() {
  shutdown(socket.fd, SHUT_RDWR);
  {
    std::lock_guard lock(mutex);
    failure = "closed";
  }
  changed.notify_all();
  reader.join();
}
void Workspace::read_loop() {
  try {
    for (;;) {
      auto p = receive_packet(socket.fd);
      std::unique_lock lock(mutex);
      changed.wait(lock,
                   [&] { return packets.size() < 32 || !failure.empty(); });
      if (!failure.empty())
        return;
      bool notify = !p.request_id.value && !wake_pending;
      wake_pending |= notify;
      packets.push_back(std::move(p));
      lock.unlock();
      changed.notify_all();
      if (notify)
        wake_ui();
    }
  } catch (const std::exception &e) {
    {
      std::lock_guard lock(mutex);
      failure = e.what();
    }
    changed.notify_all();
    wake_ui();
  }
}
Message Workspace::request(Message m) {
  RequestId id{++serial};
  send_packet(socket.fd, {id, std::move(m)});
  for (;;) {
    std::unique_lock lock(mutex);
    changed.wait(lock, [&] { return !packets.empty() || !failure.empty(); });
    if (packets.empty())
      throw std::runtime_error(failure);
    auto p = std::move(packets.front());
    packets.pop_front();
    lock.unlock();
    changed.notify_all();
    if (!p.request_id.value) {
      apply(p.message);
      continue;
    }
    if (p.request_id != id)
      throw std::runtime_error("unexpected reply ID");
    if (auto *err = std::get_if<ErrorResponse>(&p.message))
      throw Problem(err->code, err->message);
    return std::move(p.message);
  }
}
void Workspace::drain() {
  {
    std::lock_guard lock(mutex);
    wake_pending = false;
  }
  for (int i = 0; i < 128; ++i) {
    std::unique_lock lock(mutex);
    if (packets.empty()) {
      if (!failure.empty())
        throw std::runtime_error(failure);
      break;
    }
    auto p = std::move(packets.front());
    packets.pop_front();
    lock.unlock();
    changed.notify_all();
    apply(p.message);
  }
  bool more = false;
  {
    std::lock_guard lock(mutex);
    more = !packets.empty() && !wake_pending;
    wake_pending |= more;
  }
  if (more)
    wake_ui();
  if (refresh_buffer) {
    buffer = std::get<BufferSnapshot>(request(BufferGet{buffer.buffer_id}));
    refresh_buffer = false;
  }
}
void Workspace::frame(TerminalFrame f) {
  if (f.is_full_snapshot) {
    screen = std::move(f);
    return;
  }
  if (screen.session_id != f.session_id || f.generation <= screen.generation)
    return;
  screen.cursor = f.cursor;
  screen.active_screen = f.active_screen;
  screen.generation = f.generation;
  for (auto &row : f.changed)
    if (row.y < screen.changed.size())
      screen.changed[row.y] = std::move(row);
}
void Workspace::apply(Message &m) {
  if (auto p = std::get_if<PromptOpened>(&m))
    prompts.push_back(*p);
  else if (auto p = std::get_if<PromptResult>(&m))
    std::erase_if(prompts, [&](auto &v) {
      return p->prompt_id == v.prompt_id && p->prompt_epoch == v.prompt_epoch;
    });
  else if (auto a = std::get_if<AnnotationsUpdated>(&m)) {
    if (a->buffer_id == buffer.buffer_id)
      annotations = std::move(*a);
  } else if (auto n = std::get_if<NavigateEditor>(&m))
    navigation = *n;
  else if (auto d = std::get_if<BufferDiagnostics>(&m)) {
    if (d->buffer_id == buffer.buffer_id)
      diagnostics = std::move(*d);
  } else if (auto p = std::get_if<ProposalsUpdated>(&m)) {
    if (p->listing.buffer_id == buffer.buffer_id)
      proposals = std::move(p->listing);
  } else if (auto f = std::get_if<TerminalFrame>(&m)) {
    if (f->session_id == screen.session_id)
      frame(std::move(*f));
    else
      unread.insert(f->session_id);
  } else if (auto s = std::get_if<TerminalSignal>(&m)) {
    if (s->session_id != screen.session_id)
      unread.insert(s->session_id);
  } else if (auto u = std::get_if<BufferUpdated>(&m)) {
    if (u->buffer_id != buffer.buffer_id || u->buffer_rev <= buffer.buffer_rev)
      return;
    if (refresh_buffer || u->buffer_rev.value != buffer.buffer_rev.value + 1 ||
        u->end_byte > buffer.text.size() || u->start_byte > u->end_byte) {
      refresh_buffer = true;
      return;
    }
    buffer.text.replace(u->start_byte, u->end_byte - u->start_byte,
                        u->replacement_utf8);
    buffer.buffer_rev = u->buffer_rev;
    buffer.cursor_byte_offset = u->cursor_byte_offset;
    buffer.dirty = u->dirty;
    // A save push omits the new path. Its empty range can also represent
    // a cursor move at byte zero. Apply the revision now for queued input.
    if (!u->dirty && !u->start_byte && !u->end_byte &&
        u->replacement_utf8.empty())
      refresh_buffer = true;
  } else if (auto l = std::get_if<LayoutUpdated>(&m))
    layout = l->layout;
  else if (auto e = std::get_if<TerminalExited>(&m)) {
    if (e->session_id == screen.session_id) {
      terminal_exited = true;
      notice = "Terminal exited (" + std::to_string(e->exit_code) + ")";
    }
  }
}
std::vector<TerminalSummary> Workspace::sessions() {
  auto list = std::get<TerminalListing>(request(TerminalList{})).terminals;
  for (auto &t : list)
    if (!subscribed.contains(t.session_id)) {
      request(TerminalAttach{t.session_id, t.generation});
      subscribed.insert(t.session_id);
    }
  return list;
}
void Workspace::terminal(SessionId id) {

  if (id.value)
    frame(std::get<TerminalFrame>(request(TerminalAttach{id, {}})));
  else
    frame(std::get<TerminalCreated>(request(TerminalCreate{})).frame);
  subscribed.insert(screen.session_id);
  unread.erase(screen.session_id);
  auto listing = std::get<TerminalListing>(request(TerminalList{}));
  terminal_exited = std::none_of(
      listing.terminals.begin(), listing.terminals.end(), [&](const auto &t) {
        return t.session_id == screen.session_id && t.alive;
      });
  history.clear();
  scroll = last_cw = last_ch = 0;
}
void Workspace::open(BufferId id, const std::string &path) {
  buffer = std::get<BufferSnapshot>(id.value ? request(BufferGet{id})
                                             : request(BufferOpen{path}));
  annotations =
      std::get<AnnotationsUpdated>(request(AnnotationsRead{buffer.buffer_id}));
  diagnostics =
      std::get<BufferDiagnostics>(request(DiagnosticsRead{buffer.buffer_id}));
  proposals =
      std::get<ProposalListing>(request(BufferListProposals{buffer.buffer_id}));
  refresh_buffer = false;
}
void Workspace::edit(size_t start, size_t end, std::string text,
                     size_t cursor) {
  auto result = std::get<BufferEditResult>(
      request(BufferEdit{buffer.buffer_id, buffer.buffer_rev, start, end,
                         std::move(text), cursor}));
  if (refresh_buffer || !result.ok)
    open(buffer.buffer_id);
  if (!result.ok) {
    notice = "Buffer changed elsewhere. Edit again.";
  }
}
void Workspace::save(std::string path) {
  buffer = std::get<BufferSnapshot>(
      request(BufferSave{buffer.buffer_id, std::move(path)}));
  refresh_buffer = false;
}
void Workspace::resize(int cols, int rows, int cw, int ch) {
  if (terminal_exited)
    return;
  cols = std::clamp(cols, 1, 512);
  rows = std::clamp(rows, 1, std::min(512, 32768 / cols));
  if (screen.cols == cols && screen.rows == rows && last_cw == cw &&
      last_ch == ch)
    return;
  try {
    request(TerminalResize{screen.session_id, uint16_t(cols), uint16_t(rows),
                           uint16_t(cw), uint16_t(ch)});
  } catch (const Problem &e) {
    if (terminal_exited)
      return;
    throw;
  }
  last_cw = cw;
  last_ch = ch;
}
void Workspace::scroll_terminal(int lines) {
  auto id = screen.session_id;
  auto total =
      std::get<ScrollbackRows>(request(TerminalScrollbackRead{id, 0, 1})).total;
  scroll = std::clamp<int64_t>(int64_t(scroll) + lines, 0, total);
  history.clear();
  if (scroll)
    history =
        std::get<ScrollbackRows>(request(TerminalScrollbackRead{
                                     id, uint32_t(total - scroll),
                                     std::min<unsigned>(scroll, screen.rows)}))
            .rows;
}
} // namespace side2::ui
