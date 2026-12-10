#include "daemon/agent_status.hpp"
#include <algorithm>
#include <cctype>
#include <charconv>

namespace side2 {
namespace {
std::string to_lower(std::string_view s) {
  std::string out(s);
  for (auto &c : out)
    c = char(std::tolower(static_cast<unsigned char>(c)));
  return out;
}

std::string trim(std::string_view s) {
  size_t a = 0, b = s.size();
  while (a < b && std::isspace(static_cast<unsigned char>(s[a])))
    ++a;
  while (b > a && std::isspace(static_cast<unsigned char>(s[b - 1])))
    --b;
  return std::string(s.substr(a, b - a));
}

void append_utf8(std::string &out, uint32_t cp) {
  if (cp == 0)
    return;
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

// Lightweight JSON string/uint extractor for flat OSC 7501 objects.
std::optional<std::string> json_string_field(std::string_view j,
                                             std::string_view key) {
  std::string pat = "\"" + std::string(key) + "\"";
  size_t pos = j.find(pat);
  if (pos == std::string_view::npos)
    return {};
  pos += pat.size();
  while (pos < j.size() && std::isspace(static_cast<unsigned char>(j[pos])))
    ++pos;
  if (pos >= j.size() || j[pos] != ':')
    return {};
  ++pos;
  while (pos < j.size() && std::isspace(static_cast<unsigned char>(j[pos])))
    ++pos;
  if (pos >= j.size() || j[pos] != '"')
    return {};
  ++pos;
  std::string out;
  while (pos < j.size()) {
    char c = j[pos++];
    if (c == '\\' && pos < j.size()) {
      char n = j[pos++];
      if (n == 'n')
        out.push_back('\n');
      else if (n == 't')
        out.push_back('\t');
      else
        out.push_back(n);
    } else if (c == '"') {
      return out;
    } else {
      out.push_back(c);
    }
  }
  return {};
}

std::optional<uint64_t> json_uint_field(std::string_view j,
                                        std::string_view key) {
  std::string pat = "\"" + std::string(key) + "\"";
  size_t pos = j.find(pat);
  if (pos == std::string_view::npos)
    return {};
  pos += pat.size();
  while (pos < j.size() && std::isspace(static_cast<unsigned char>(j[pos])))
    ++pos;
  if (pos >= j.size() || j[pos] != ':')
    return {};
  ++pos;
  while (pos < j.size() && std::isspace(static_cast<unsigned char>(j[pos])))
    ++pos;
  uint64_t val = 0;
  auto [ptr, ec] = std::from_chars(j.data() + pos, j.data() + j.size(), val);
  if (ec == std::errc())
    return val;
  return {};
}

bool contains_ci(std::string_view hay, std::string_view needle) {
  return to_lower(hay).find(to_lower(needle)) != std::string::npos;
}

bool has_braille_spinner(std::string_view s) {
  // UTF-8 Braille patterns U+2800..U+28FF: E2 A0 80 .. E2 A3 BF
  for (size_t i = 0; i + 2 < s.size(); ++i) {
    uint8_t b0 = uint8_t(s[i]), b1 = uint8_t(s[i + 1]);
    if (b0 == 0xE2 && b1 >= 0xA0 && b1 <= 0xA3)
      return true;
  }
  return false;
}
} // namespace

const char *agent_state_name(AgentState s) {
  switch (s) {
  case AgentState::Unknown:
    return "unknown";
  case AgentState::Idle:
    return "idle";
  case AgentState::Working:
    return "working";
  case AgentState::Blocked:
    return "blocked";
  case AgentState::Exited:
    return "exited";
  }
  return "unknown";
}

std::optional<AgentState> parse_agent_state(std::string_view s) {
  auto low = to_lower(trim(s));
  if (low == "unknown" || low == "none")
    return AgentState::Unknown;
  if (low == "idle" || low == "ready" || low == "waiting" || low == "done")
    return AgentState::Idle;
  if (low == "working" || low == "busy" || low == "running" ||
      low == "thinking")
    return AgentState::Working;
  if (low == "blocked" || low == "attention" || low == "approval" ||
      low == "needs_input" || low == "prompt")
    return AgentState::Blocked;
  if (low == "exited" || low == "stopped")
    return AgentState::Exited;
  return {};
}

std::optional<AgentReport> parse_osc7501_payload(SessionId sid,
                                                 std::string_view raw) {
  auto body = trim(raw);
  if (body.empty() || body.size() > 4096)
    return {};
  AgentReport r;
  r.session_id = sid;
  r.source = "osc7501";
  if (body.front() == '{') {
    if (auto st = json_string_field(body, "state")) {
      if (auto parsed = parse_agent_state(*st))
        r.state = *parsed;
      else
        return {};
    } else {
      return {};
    }
    if (auto d = json_string_field(body, "detail"))
      r.detail = *d;
    if (auto h = json_string_field(body, "harness"))
      r.harness = *h;
    if (auto src = json_string_field(body, "source"))
      r.source = *src;
    if (auto ext = json_string_field(body, "session_id"))
      r.external_session_id = *ext;
    if (auto seq = json_uint_field(body, "seq"))
      r.seq = *seq;
    return r;
  }
  // Key=value;key2=value2 form
  bool found_state = false;
  size_t pos = 0;
  while (pos < body.size()) {
    size_t semi = body.find(';', pos);
    if (semi == std::string::npos)
      semi = body.size();
    auto part = body.substr(pos, semi - pos);
    pos = semi + 1;
    size_t eq = part.find('=');
    if (eq == std::string::npos) {
      if (!found_state) {
        if (auto parsed = parse_agent_state(part)) {
          r.state = *parsed;
          found_state = true;
        }
      }
      continue;
    }
    auto k = to_lower(trim(part.substr(0, eq)));
    auto v = trim(part.substr(eq + 1));
    if (k == "state" || k == "status") {
      if (auto parsed = parse_agent_state(v)) {
        r.state = *parsed;
        found_state = true;
      }
    } else if (k == "detail" || k == "msg" || k == "message") {
      r.detail = v;
    } else if (k == "harness") {
      r.harness = v;
    } else if (k == "source") {
      r.source = v;
    } else if (k == "session_id") {
      r.external_session_id = v;
    } else if (k == "seq") {
      uint64_t seq_val = 0;
      auto [ptr, ec] =
          std::from_chars(v.data(), v.data() + v.size(), seq_val);
      if (ec == std::errc())
        r.seq = seq_val;
    }
  }
  if (!found_state)
    return {};
  return r;
}

std::vector<AgentReport>
Osc7501Scanner::feed(SessionId sid, std::span<const uint8_t> bytes) {
  std::vector<AgentReport> out;
  for (uint8_t b : bytes) {
    switch (phase) {
    case Phase::Ground:
      if (b == 0x1B)
        phase = Phase::Esc;
      break;
    case Phase::Esc:
      if (b == ']') {
        phase = Phase::OscNum;
        num_buf.clear();
      } else {
        phase = (b == 0x1B) ? Phase::Esc : Phase::Ground;
      }
      break;
    case Phase::OscNum:
      if (b >= '0' && b <= '9' && num_buf.size() < 8) {
        num_buf.push_back(char(b));
      } else if (b == ';' && num_buf == "7501") {
        phase = Phase::Payload;
        payload.clear();
      } else {
        phase = (b == 0x1B) ? Phase::Esc : Phase::Ground;
      }
      break;
    case Phase::Payload:
      if (b == 0x07) {
        if (auto rep = parse_osc7501_payload(sid, payload))
          out.push_back(std::move(*rep));
        payload.clear();
        phase = Phase::Ground;
      } else if (b == 0x1B) {
        phase = Phase::PayloadEsc;
      } else if (payload.size() < 4096) {
        payload.push_back(char(b));
      } else {
        payload.clear();
        phase = Phase::Ground;
      }
      break;
    case Phase::PayloadEsc:
      if (b == '\\') {
        if (auto rep = parse_osc7501_payload(sid, payload))
          out.push_back(std::move(*rep));
        payload.clear();
        phase = Phase::Ground;
      } else {
        payload.clear();
        phase = (b == ']') ? Phase::OscNum : Phase::Ground;
        num_buf.clear();
      }
      break;
    }
  }
  return out;
}

std::vector<std::string> frame_plain_lines(const TerminalFrame &frame) {
  std::vector<std::string> lines;
  lines.reserve(frame.changed.size());
  for (const auto &row : frame.changed) {
    std::string line;
    line.reserve(row.cells.size());
    for (const auto &cell : row.cells) {
      if (cell.grapheme.empty()) {
        line.push_back(' ');
      } else {
        for (uint32_t cp : cell.grapheme)
          append_utf8(line, cp);
      }
    }
    while (!line.empty() && line.back() == ' ')
      line.pop_back();
    lines.push_back(std::move(line));
  }
  return lines;
}

AgentStatusTracker::AgentStatusTracker(SessionId id) : sid(id) {
  resolved.session_id = sid;
  resolved.state = AgentState::Unknown;
  resolved.source = "unknown";
}

void AgentStatusTracker::set_identity(std::string h, std::string ext_id) {
  if (!h.empty())
    harness = std::move(h);
  if (!ext_id.empty())
    external_session_id = std::move(ext_id);
  recompute();
}

void AgentStatusTracker::set_alive(bool is_alive) {
  alive = is_alive;
  recompute();
}

void AgentStatusTracker::apply_report(const AgentReport &r) {
  bool is_hook = (to_lower(r.source) == "hook");
  if (is_hook) {
    // Reject stale hook sequence numbers
    if (has_hook && r.seq > 0 && hook_report.seq > 0 &&
        r.seq < hook_report.seq)
      return;
    // If we know the session's external_session_id and hook specifies a
    // different one, ignore mismatched hook events!
    if (!external_session_id.empty() && !r.external_session_id.empty() &&
        external_session_id != r.external_session_id)
      return;
    if (!r.harness.empty())
      harness = r.harness;
    if (!r.external_session_id.empty())
      external_session_id = r.external_session_id;
    has_hook = true;
    hook_report = r;
  } else {
    if (has_explicit && r.seq > 0 && explicit_report.seq > 0 &&
        r.seq < explicit_report.seq)
      return;
    if (!r.harness.empty())
      harness = r.harness;
    if (!r.external_session_id.empty())
      external_session_id = r.external_session_id;
    has_explicit = true;
    explicit_report = r;
    if (explicit_report.source.empty())
      explicit_report.source = "report";
  }
  recompute();
}

void AgentStatusTracker::observe_screen(const std::vector<std::string> &lines) {
  screen_state = AgentState::Unknown;
  screen_source.clear();
  screen_detail.clear();
  screen_is_approval = false;

  // Scan bottom ~16 non-empty lines for approval prompts, spinners, and prompts
  std::vector<std::string> recent;
  for (auto it = lines.rbegin(); it != lines.rend() && recent.size() < 16;
       ++it) {
    auto t = trim(*it);
    if (!t.empty())
      recent.push_back(std::move(t));
  }

  // 1. High-priority approval / confirmation prompt detection
  static const char *approval_markers[] = {
      "do you want to proceed",
      "allow once",
      "allow for this session",
      "allow always",
      "approve this",
      "approve tool",
      "permission requested",
      "waiting for approval",
      "waiting for confirmation",
      "esc to cancel",
      "yes, allow",
      "[y/n]",
      "[y/n/a]",
  };
  for (const auto &line : recent) {
    for (const char *pat : approval_markers) {
      if (contains_ci(line, pat)) {
        screen_state = AgentState::Blocked;
        screen_source = "screen:approval";
        screen_detail = line.size() > 96 ? line.substr(0, 96) : line;
        screen_is_approval = true;
        recompute();
        return;
      }
    }
  }

  // 2. Harness-aware screen classifier (working vs idle — NEVER collapses
  //    arbitrary shell output into idle!)
  bool known_harness = !harness.empty();
  for (const auto &line : recent) {
    if (contains_ci(line, "claude code") || contains_ci(line, "codex") ||
        contains_ci(line, "antigravity") || contains_ci(line, "esc to interrupt"))
      known_harness = true;
  }

  if (known_harness) {
    for (const auto &line : recent) {
      if (has_braille_spinner(line) || contains_ci(line, "esc to interrupt") ||
          contains_ci(line, "thinking…") || contains_ci(line, "thinking...") ||
          contains_ci(line, "working…") || contains_ci(line, "working...")) {
        screen_state = AgentState::Working;
        screen_source = "screen:working";
        screen_detail = line.size() > 96 ? line.substr(0, 96) : line;
        recompute();
        return;
      }
    }
    for (size_t i = 0; i < std::min<size_t>(recent.size(), 4); ++i) {
      const auto &line = recent[i];
      if (line.starts_with("❯") || line.starts_with("›") ||
          line.starts_with("codex>") || line.starts_with("agy>") ||
          contains_ci(line, "try \"")) {
        screen_state = AgentState::Idle;
        screen_source = "screen:prompt";
        screen_detail = "Ready for input";
        recompute();
        return;
      }
    }
  }

  // Default: explicit Unknown (never collapsed into Idle!)
  recompute();
}

void AgentStatusTracker::observe_frame(const TerminalFrame &frame) {
  observe_screen(frame_plain_lines(frame));
}

void AgentStatusTracker::recompute() {
  AgentStatusUpdate next;
  next.session_id = sid;
  next.harness = harness;
  next.external_session_id = external_session_id;

  if (!alive) {
    next.state = AgentState::Exited;
    next.source = "process";
    next.detail = "Process exited";
  } else if (has_explicit && explicit_report.state != AgentState::Unknown) {
    // Precedence 1: Explicit OSC 7501 or structured AgentReport
    // (Exception: if explicit is Working and a visible approval prompt appears
    // AFTER? No: explicit OSC 7501 is authoritative by contract; harnesses
    // emitting OSC 7501 emit blocked themselves, while non-OSC harnesses don't
    // have has_explicit set.)
    next.state = explicit_report.state;
    next.source = explicit_report.source;
    next.detail = explicit_report.detail;
    next.seq = explicit_report.seq;
  } else if (screen_is_approval) {
    // Precedence 2: Visible approval / blocked prompt on screen
    next.state = AgentState::Blocked;
    next.source = screen_source;
    next.detail = screen_detail;
  } else if (has_hook && hook_report.state != AgentState::Unknown) {
    // Precedence 3: Hook state
    next.state = hook_report.state;
    next.source = hook_report.source;
    next.detail = hook_report.detail;
    next.seq = hook_report.seq;
  } else if (screen_state != AgentState::Unknown) {
    // Precedence 4: Screen classifier
    next.state = screen_state;
    next.source = screen_source;
    next.detail = screen_detail;
  } else {
    // Precedence 5: Explicit Unknown (never collapsed into Idle!)
    next.state = AgentState::Unknown;
    next.source = "unknown";
    next.detail.clear();
  }

  if (next.state != resolved.state || next.source != resolved.source ||
      next.detail != resolved.detail || next.harness != resolved.harness ||
      next.external_session_id != resolved.external_session_id ||
      next.seq != resolved.seq) {
    resolved = std::move(next);
    dirty = true;
  }
}

bool AgentStatusTracker::take_changed() {
  bool was = dirty;
  dirty = false;
  return was;
}

} // namespace side2
