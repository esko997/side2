// `side2ctl ws-serve` — Phone Protocol v1 bridge. See docs/PHONE_PROTOCOL.md.
#include "tools/ws_bridge.hpp"
#include "shared/io.hpp"
#include <algorithm>
#include <arpa/inet.h>
#include <cerrno>
#include <csignal>
#include <cstring>
#include <fcntl.h>
#include <filesystem>
#include <functional>
#include <ghostty/vt.h>
#include <iostream>
#include <limits.h>
#include <map>
#include <memory>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <nlohmann/json.hpp>
#include <sys/epoll.h>
#include <sys/random.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

namespace side2::phone {
using json = nlohmann::json;

// ---------------------------------------------------------------------------
// SHA-1 / Base64 (only for Sec-WebSocket-Accept)
// ---------------------------------------------------------------------------
std::string sha1(std::string_view data) {
  uint32_t h[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
  std::string msg(data);
  uint64_t bits = uint64_t(data.size()) * 8;
  msg.push_back(char(0x80));
  while (msg.size() % 64 != 56)
    msg.push_back('\0');
  for (int i = 7; i >= 0; --i)
    msg.push_back(char((bits >> (i * 8)) & 0xff));
  auto rol = [](uint32_t v, int n) { return (v << n) | (v >> (32 - n)); };
  for (size_t off = 0; off < msg.size(); off += 64) {
    uint32_t w[80];
    for (int i = 0; i < 16; ++i)
      w[i] = uint32_t(uint8_t(msg[off + i * 4])) << 24 |
             uint32_t(uint8_t(msg[off + i * 4 + 1])) << 16 |
             uint32_t(uint8_t(msg[off + i * 4 + 2])) << 8 |
             uint32_t(uint8_t(msg[off + i * 4 + 3]));
    for (int i = 16; i < 80; ++i)
      w[i] = rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
    for (int i = 0; i < 80; ++i) {
      uint32_t f, k;
      if (i < 20) {
        f = (b & c) | (~b & d);
        k = 0x5A827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ED9EBA1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8F1BBCDC;
      } else {
        f = b ^ c ^ d;
        k = 0xCA62C1D6;
      }
      uint32_t t = rol(a, 5) + f + e + k + w[i];
      e = d;
      d = c;
      c = rol(b, 30);
      b = a;
      a = t;
    }
    h[0] += a;
    h[1] += b;
    h[2] += c;
    h[3] += d;
    h[4] += e;
  }
  std::string out;
  for (uint32_t v : h)
    for (int i = 3; i >= 0; --i)
      out.push_back(char((v >> (i * 8)) & 0xff));
  return out;
}

std::string base64(std::string_view data) {
  static const char *tbl =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  size_t i = 0;
  for (; i + 2 < data.size(); i += 3) {
    uint32_t v = uint32_t(uint8_t(data[i])) << 16 |
                 uint32_t(uint8_t(data[i + 1])) << 8 | uint8_t(data[i + 2]);
    out += tbl[(v >> 18) & 63];
    out += tbl[(v >> 12) & 63];
    out += tbl[(v >> 6) & 63];
    out += tbl[v & 63];
  }
  if (i < data.size()) {
    uint32_t v = uint32_t(uint8_t(data[i])) << 16;
    if (i + 1 < data.size())
      v |= uint32_t(uint8_t(data[i + 1])) << 8;
    out += tbl[(v >> 18) & 63];
    out += tbl[(v >> 12) & 63];
    out += i + 1 < data.size() ? tbl[(v >> 6) & 63] : '=';
    out += '=';
  }
  return out;
}

std::string websocket_accept(std::string_view client_key) {
  return base64(
      sha1(std::string(client_key) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"));
}

bool constant_time_equal(std::string_view a, std::string_view b) {
  // Length is not secret (tokens have a fixed format); content is.
  unsigned diff = unsigned(a.size() ^ b.size());
  for (size_t i = 0; i < a.size(); ++i)
    diff |= unsigned(uint8_t(a[i]) ^ uint8_t(i < b.size() ? b[i] : 0));
  return diff == 0;
}

size_t utf8_complete_prefix(std::string_view s) {
  size_t n = s.size();
  for (size_t back = 1; back <= 3 && back <= n; ++back) {
    uint8_t c = uint8_t(s[n - back]);
    if ((c & 0xC0) == 0x80)
      continue; // continuation byte: keep looking for the lead
    size_t need = (c & 0xE0) == 0xC0   ? 2
                  : (c & 0xF0) == 0xE0 ? 3
                  : (c & 0xF8) == 0xF0 ? 4
                                       : 1;
    return back < need ? n - back : n;
  }
  return n;
}

std::string default_token_path() {
  const char *xdg = getenv("XDG_CONFIG_HOME");
  std::string base = xdg && *xdg ? std::string(xdg)
                                 : std::string(getenv("HOME") ? getenv("HOME")
                                                              : ".") +
                                       "/.config";
  return base + "/side2/phone_token";
}

namespace {

std::string trim(std::string s) {
  auto b = s.find_first_not_of(" \t\r\n");
  auto e = s.find_last_not_of(" \t\r\n");
  return b == s.npos ? std::string{} : s.substr(b, e - b + 1);
}

std::string lower(std::string s) {
  for (auto &ch : s)
    ch = char(std::tolower(uint8_t(ch)));
  return s;
}

std::string hex(const uint8_t *p, size_t n) {
  static const char *d = "0123456789abcdef";
  std::string out;
  for (size_t i = 0; i < n; ++i) {
    out += d[p[i] >> 4];
    out += d[p[i] & 15];
  }
  return out;
}

// Reads (or creates, 0600) the bearer token file.
std::string load_token(const std::string &path) {
  struct stat st{};
  if (stat(path.c_str(), &st) == 0) {
    if (st.st_uid != geteuid() || (st.st_mode & 077) != 0)
      throw std::runtime_error("token file must be owned by you with mode "
                               "0600: " +
                               path + " (chmod 600 it)");
    FILE *f = fopen(path.c_str(), "r");
    if (!f)
      throw std::runtime_error("cannot read token file: " + path);
    char buf[512]{};
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    auto tok = trim(std::string(buf, n));
    if (tok.size() < 16)
      throw std::runtime_error("token in " + path +
                               " is too short (need >= 16 chars)");
    return tok;
  }
  if (auto dir = std::filesystem::path(path).parent_path(); !dir.empty())
    std::filesystem::create_directories(dir);
  uint8_t raw[32];
  size_t got = 0;
  while (got < sizeof raw) {
    auto n = getrandom(raw + got, sizeof raw - got, 0);
    if (n < 0 && errno == EINTR)
      continue;
    sys_check(n > 0, "getrandom");
    got += size_t(n);
  }
  auto tok = hex(raw, sizeof raw);
  int fd = open(path.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                0600);
  sys_check(fd >= 0, "create token file");
  auto line = tok + "\n";
  bool ok = write(fd, line.data(), line.size()) == ssize_t(line.size());
  close(fd);
  if (!ok)
    throw std::runtime_error("failed writing token file: " + path);
  std::cerr << "side2 phone bridge: generated a new token in " << path << '\n';
  return tok;
}

std::string url_decode(std::string_view s) {
  std::string out;
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '%' && i + 2 < s.size() && std::isxdigit(uint8_t(s[i + 1])) &&
        std::isxdigit(uint8_t(s[i + 2]))) {
      out.push_back(char(std::stoi(std::string(s.substr(i + 1, 2)), nullptr, 16)));
      i += 2;
    } else if (s[i] == '+') {
      out.push_back(' ');
    } else {
      out.push_back(s[i]);
    }
  }
  return out;
}

std::string query_param(std::string_view target, std::string_view key) {
  auto q = target.find('?');
  if (q == target.npos)
    return {};
  auto query = target.substr(q + 1);
  while (!query.empty()) {
    auto amp = query.find('&');
    auto pair = query.substr(0, amp);
    auto eq = pair.find('=');
    if (pair.substr(0, eq) == key)
      return eq == pair.npos ? std::string{} : url_decode(pair.substr(eq + 1));
    if (amp == query.npos)
      break;
    query.remove_prefix(amp + 1);
  }
  return {};
}

void set_nonblock(int fd) {
  int flags = fcntl(fd, F_GETFL, 0);
  if (flags >= 0)
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

// ---------------------------------------------------------------------------
// side2d -> JSON
// ---------------------------------------------------------------------------
const char *error_name(ErrorCode c) {
  switch (c) {
  case ErrorCode::Invalid:
    return "invalid";
  case ErrorCode::Version:
    return "version";
  case ErrorCode::Missing:
    return "missing";
  case ErrorCode::RevisionConflict:
    return "revision_conflict";
  case ErrorCode::Limit:
    return "limit";
  case ErrorCode::Io:
    return "io";
  }
  return "invalid";
}

const char *agent_state_name(AgentState s) {
  switch (s) {
  case AgentState::Idle:
    return "idle";
  case AgentState::Working:
    return "working";
  case AgentState::Blocked:
    return "blocked";
  case AgentState::Exited:
    return "exited";
  default:
    return "unknown";
  }
}

void append_utf8(std::string &out, uint32_t cp) {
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

json color_json(const Color &c) {
  if (c.tag == ColorTag::Palette)
    return c.index;
  if (c.tag == ColorTag::RGB) {
    char buf[8];
    snprintf(buf, sizeof buf, "#%02x%02x%02x", c.r, c.g, c.b);
    return buf;
  }
  return nullptr;
}

bool same_style(const Cell &a, const Cell &b) {
  return a.fg.tag == b.fg.tag && a.fg.index == b.fg.index && a.fg.r == b.fg.r &&
         a.fg.g == b.fg.g && a.fg.b == b.fg.b && a.bg.tag == b.bg.tag &&
         a.bg.index == b.bg.index && a.bg.r == b.bg.r && a.bg.g == b.bg.g &&
         a.bg.b == b.bg.b && a.attrs == b.attrs && a.underline == b.underline;
}

// One screen row as plain text plus styled runs whose "t" fields concatenate
// to the untrimmed row text. Wide-character spacer cells are skipped.
json row_json(const Row &row) {
  json runs = json::array();
  std::string text, cur;
  const Cell *style = nullptr;
  auto flush = [&] {
    if (!style || cur.empty())
      return;
    json r{{"t", cur}};
    if (auto fg = color_json(style->fg); !fg.is_null())
      r["fg"] = fg;
    if (auto bg = color_json(style->bg); !bg.is_null())
      r["bg"] = bg;
    if (style->attrs)
      r["a"] = style->attrs;
    if (style->underline)
      r["u"] = style->underline;
    runs.push_back(std::move(r));
    cur.clear();
  };
  for (const auto &c : row.cells) {
    if (c.wide >= 2)
      continue;
    if (style && !same_style(*style, c))
      flush();
    style = &c;
    std::string g;
    for (uint32_t cp : c.grapheme)
      append_utf8(g, cp);
    if (g.empty())
      g = " ";
    cur += g;
    text += g;
  }
  flush();
  // Trailing blanks with no background or attributes carry no information
  // (inverse or underlined spaces are visible, so those runs are kept).
  while (!runs.empty() && !runs.back().contains("bg") &&
         !runs.back().contains("a") && !runs.back().contains("u")) {
    auto t = runs.back()["t"].get<std::string>();
    auto e = t.find_last_not_of(' ');
    if (e == t.npos) {
      runs.erase(runs.size() - 1);
      continue;
    }
    if (e + 1 < t.size())
      runs.back()["t"] = t.substr(0, e + 1);
    break;
  }
  while (!text.empty() && text.back() == ' ')
    text.pop_back();
  return {{"y", row.y}, {"text", text}, {"runs", runs}};
}

json frame_json(const TerminalFrame &f) {
  json lines = json::array();
  for (const auto &r : f.changed)
    lines.push_back(row_json(r));
  return {{"type", f.is_full_snapshot ? "terminal.snapshot" : "terminal.diff"},
          {"session_id", f.session_id.value},
          {"generation", f.generation.value},
          {"cols", f.cols},
          {"rows", f.rows},
          {"active_screen", f.active_screen},
          {"cursor",
           {{"x", f.cursor.x},
            {"y", f.cursor.y},
            {"visible", f.cursor.visible},
            {"style", f.cursor.style}}},
          {"lines", std::move(lines)}};
}

json agent_json(const AgentStatusUpdate &a) {
  return {{"state", agent_state_name(a.state)},
          {"harness", a.harness},
          {"detail", a.detail},
          {"source", a.source},
          {"external_session_id", a.external_session_id},
          {"seq", a.seq}};
}

json prompt_json(const PromptOpened &p) {
  return {{"prompt_id", p.prompt_id},     {"prompt_epoch", p.prompt_epoch},
          {"session_id", p.session_id.value}, {"question", p.question},
          {"options", p.options},         {"daemon_id", p.daemon_id.value}};
}

json labels_json(const std::vector<Label> &labels) {
  json out = json::object();
  for (const auto &l : labels)
    out[l.key] = l.value;
  return out;
}

json workspace_json(const WorkspaceState &ws) {
  json spaces = json::array(), tabs = json::array();
  for (const auto &s : ws.spaces) {
    json order = json::array();
    for (auto t : s.tab_order)
      order.push_back(t.value);
    spaces.push_back({{"space_id", s.space_id.value},
                      {"name", s.name},
                      {"cwd", s.cwd},
                      {"active_tab_id", s.active_tab_id.value},
                      {"tab_order", order},
                      {"labels", labels_json(s.labels)}});
  }
  for (const auto &t : ws.tabs) {
    json panes = json::array();
    for (const auto &n : t.nodes) {
      if (n.is_split)
        continue;
      json p{{"kind", n.kind == PaneKind::Editor   ? "editor"
                      : n.kind == PaneKind::Custom ? "custom"
                                                   : "terminal"}};
      if (n.session_id.value)
        p["session_id"] = n.session_id.value;
      if (n.buffer_id.value)
        p["buffer_id"] = n.buffer_id.value;
      if (!n.pane_name.empty())
        p["pane_name"] = n.pane_name;
      if (!n.keep.harness.empty())
        p["harness"] = n.keep.harness;
      if (!n.keep.cwd.empty())
        p["cwd"] = n.keep.cwd;
      panes.push_back(std::move(p));
    }
    tabs.push_back({{"tab_id", t.tab_id.value},
                    {"space_id", t.space_id.value},
                    {"title", t.title},
                    {"pinned", t.pinned},
                    {"panes", std::move(panes)},
                    {"labels", labels_json(t.labels)}});
  }
  return {{"workspace_rev", ws.workspace_rev},
          {"active_space_id", ws.active_space_id.value},
          {"spaces", std::move(spaces)},
          {"tabs", std::move(tabs)}};
}

// ---------------------------------------------------------------------------
// terminal.key names -> Ghostty key codes (encoded by side2d's key encoder,
// so cursor-key and keypad modes are honored like on the desktop)
// ---------------------------------------------------------------------------
struct KeySpec {
  uint32_t key{};
  std::string utf8;
  bool ok{};
};

KeySpec key_spec(const std::string &name, bool shift) {
  static const std::map<std::string, uint32_t> named = {
      {"enter", GHOSTTY_KEY_ENTER},         {"return", GHOSTTY_KEY_ENTER},
      {"escape", GHOSTTY_KEY_ESCAPE},       {"esc", GHOSTTY_KEY_ESCAPE},
      {"tab", GHOSTTY_KEY_TAB},             {"backspace", GHOSTTY_KEY_BACKSPACE},
      {"delete", GHOSTTY_KEY_DELETE},       {"del", GHOSTTY_KEY_DELETE},
      {"insert", GHOSTTY_KEY_INSERT},       {"up", GHOSTTY_KEY_ARROW_UP},
      {"arrowup", GHOSTTY_KEY_ARROW_UP},    {"down", GHOSTTY_KEY_ARROW_DOWN},
      {"arrowdown", GHOSTTY_KEY_ARROW_DOWN}, {"left", GHOSTTY_KEY_ARROW_LEFT},
      {"arrowleft", GHOSTTY_KEY_ARROW_LEFT}, {"right", GHOSTTY_KEY_ARROW_RIGHT},
      {"arrowright", GHOSTTY_KEY_ARROW_RIGHT}, {"home", GHOSTTY_KEY_HOME},
      {"end", GHOSTTY_KEY_END},             {"pageup", GHOSTTY_KEY_PAGE_UP},
      {"page_up", GHOSTTY_KEY_PAGE_UP},     {"pagedown", GHOSTTY_KEY_PAGE_DOWN},
      {"page_down", GHOSTTY_KEY_PAGE_DOWN},
  };
  KeySpec k;
  auto l = lower(name);
  if (auto it = named.find(l); it != named.end()) {
    k.key = it->second;
    k.ok = true;
    return k;
  }
  if (l == "space") {
    k.key = GHOSTTY_KEY_SPACE;
    k.utf8 = " ";
    k.ok = true;
    return k;
  }
  if (l.size() >= 2 && l.size() <= 3 && l[0] == 'f' &&
      std::all_of(l.begin() + 1, l.end(), [](char c) { return std::isdigit(uint8_t(c)); })) {
    int n = std::stoi(l.substr(1));
    if (n >= 1 && n <= 12) {
      k.key = GHOSTTY_KEY_F1 + uint32_t(n - 1);
      k.ok = true;
    }
    return k;
  }
  if (name.size() == 1) {
    char c = name[0];
    if (std::isalpha(uint8_t(c))) {
      char lc = char(std::tolower(uint8_t(c)));
      k.key = GHOSTTY_KEY_A + uint32_t(lc - 'a');
      k.utf8 = std::string(1, (shift || std::isupper(uint8_t(c)))
                                  ? char(std::toupper(uint8_t(lc)))
                                  : lc);
    } else if (c == '0') {
      k.key = GHOSTTY_KEY_DIGIT_0;
      k.utf8 = "0";
    } else if (c >= '1' && c <= '9') {
      k.key = GHOSTTY_KEY_DIGIT_1 + uint32_t(c - '1');
      k.utf8 = std::string(1, c);
    } else if (uint8_t(c) >= 0x20 && uint8_t(c) < 0x7f) {
      k.key = 0; // no physical key: the encoder emits the text
      k.utf8 = std::string(1, c);
    } else {
      return k;
    }
    k.ok = true;
    return k;
  }
  // A single non-ASCII character (e.g. "é") is sent as text.
  if (!name.empty() && name.size() <= 4 && valid_utf8(name) &&
      utf8_complete_prefix(name) == name.size() && uint8_t(name[0]) >= 0xC0) {
    k.key = 0;
    k.utf8 = name;
    k.ok = true;
  }
  return k;
}

uint16_t parse_mods(const json &m) {
  uint16_t out = 0;
  auto one = [&](std::string s) {
    s = lower(trim(s));
    if (s == "shift")
      out |= GHOSTTY_MODS_SHIFT;
    else if (s == "ctrl" || s == "control")
      out |= GHOSTTY_MODS_CTRL;
    else if (s == "alt" || s == "meta" || s == "option")
      out |= GHOSTTY_MODS_ALT;
    else if (s == "super" || s == "cmd")
      out |= GHOSTTY_MODS_SUPER;
    else if (!s.empty())
      throw std::invalid_argument("unknown modifier: " + s);
  };
  if (m.is_array()) {
    for (const auto &x : m)
      if (x.is_string())
        one(x.get<std::string>());
  } else if (m.is_string()) {
    std::string s = m.get<std::string>();
    size_t start = 0;
    while (start <= s.size()) {
      auto plus = s.find('+', start);
      one(s.substr(start, plus == s.npos ? s.npos : plus - start));
      if (plus == s.npos)
        break;
      start = plus + 1;
    }
  } else if (m.is_number_unsigned()) {
    out = uint16_t(m.get<uint32_t>());
  }
  return out;
}

// ---------------------------------------------------------------------------
// Server
// ---------------------------------------------------------------------------
constexpr size_t max_http_header = 16 * 1024;
constexpr size_t max_message = 1024 * 1024;   // client -> bridge JSON
constexpr size_t pause_daemon_at = 4u << 20;  // stop reading side2d above this
constexpr size_t drop_client_at = 64u << 20;  // hard ceiling per phone
constexpr size_t max_clients = 32;
constexpr uint32_t max_tail_bytes = 1024 * 1024;

volatile sig_atomic_t g_stop = 0;
void on_signal(int) { g_stop = 1; }

struct Options {
  std::string listen = "127.0.0.1:8782";
  std::string token, token_file, socket;
  bool print_token{};
};

struct Job {
  std::string request; // JSON request type, "" for internal jobs
  json id;             // echoed; null when the client sent none
  size_t remaining{};
  std::vector<Message> parts;
  std::vector<bool> failed;
  std::string err_code, err_msg;
  bool soft{}; // failed parts are tolerated (older daemons)
  std::function<void(Job &)> done;
};

struct Conn {
  uint64_t cid{};
  Fd tcp, daemon;
  std::string peer;
  std::string in, out;
  bool upgraded{}, close_after_flush{}, dead{}, daemon_paused{};
  std::vector<uint8_t> din, dout;
  uint64_t seq{};
  std::map<uint64_t, std::pair<std::shared_ptr<Job>, size_t>> pending;
  std::string msg;
  bool in_msg{};
  uint8_t msg_op{};
  bool welcomed{}, hello_retried{};
  Welcome hello;
  std::map<uint64_t, std::string> policy;           // session -> sizing policy
  std::map<uint64_t, PromptOpened> prompts;         // open questions
  std::map<uint64_t, std::pair<bool, bool>> flags;  // session -> attention, unread
  uint64_t answers{};
};

class Server {
public:
  Server(Options o, std::string token) : opt(std::move(o)), token(std::move(token)) {}
  int run();

private:
  Options opt;
  std::string token, host_name;
  Fd ep, listener;
  uint64_t next_cid{1};
  std::map<uint64_t, std::unique_ptr<Conn>> conns;
  std::map<int, uint64_t> by_fd;

  void watch(int fd, uint32_t events, int op) {
    epoll_event ev{};
    ev.events = events;
    ev.data.fd = fd;
    epoll_ctl(ep.fd, op, fd, &ev);
  }
  void rearm(Conn &c) {
    if (c.tcp.fd >= 0)
      watch(c.tcp.fd, EPOLLIN | EPOLLRDHUP | (c.out.empty() ? 0u : unsigned(EPOLLOUT)),
            EPOLL_CTL_MOD);
    if (c.daemon.fd >= 0) {
      uint32_t ev = c.dout.empty() ? 0u : unsigned(EPOLLOUT);
      if (!c.daemon_paused)
        ev |= EPOLLIN;
      watch(c.daemon.fd, ev | EPOLLRDHUP, EPOLL_CTL_MOD);
    }
  }

  void bind_listener();
  void accept_all();
  void on_tcp(Conn &c, uint32_t events);
  void on_daemon(Conn &c, uint32_t events);
  void flush_tcp(Conn &c);
  void flush_daemon(Conn &c);
  void handle_http(Conn &c);
  void http_reply(Conn &c, const std::string &status, const std::string &body,
                  const std::string &extra = {});
  void handle_ws(Conn &c);
  void ws_send(Conn &c, uint8_t op, std::string_view payload);
  void ws_close(Conn &c, uint16_t code, std::string_view reason);
  void send_json(Conn &c, const json &j);
  void respond(Conn &c, const std::string &type, const json &id, json result);
  void fail(Conn &c, const std::string &type, const json &id,
            const std::string &code, const std::string &message,
            json result = nullptr);
  std::shared_ptr<Job> job(Conn &c, std::string type, json id,
                           std::vector<Message> parts,
                           std::function<void(Job &)> done, bool soft = false);
  void start_daemon(Conn &c);
  void send_hello(Conn &c, uint16_t version);
  void handle_json(Conn &c, std::string_view text);
  void handle_packet(Conn &c, Packet p);
  void handle_push(Conn &c, Message &m);
  json inbox(Conn &c, Job &j, size_t terminals, size_t agents, size_t prompts,
             size_t workspace);
  void drop(Conn &c) { c.dead = true; }
};

void Server::bind_listener() {
  std::string host = opt.listen, port;
  if (!host.empty() && host[0] == '[') {
    auto close = host.find(']');
    if (close == host.npos)
      throw std::runtime_error("bad --listen address: " + opt.listen);
    port = close + 2 <= host.size() ? host.substr(close + 2) : "";
    host = host.substr(1, close - 1);
  } else if (auto colon = host.rfind(':'); colon != host.npos) {
    port = host.substr(colon + 1);
    host = host.substr(0, colon);
  } else if (!host.empty() &&
             std::all_of(host.begin(), host.end(), [](char c) { return std::isdigit(uint8_t(c)); })) {
    port = host;
    host.clear();
  }
  if (host.empty())
    host = "127.0.0.1";
  if (port.empty())
    port = "8782";
  addrinfo hints{}, *res = nullptr;
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  hints.ai_flags = AI_PASSIVE | AI_NUMERICSERV;
  if (int rc = getaddrinfo(host.c_str(), port.c_str(), &hints, &res); rc != 0)
    throw std::runtime_error("cannot resolve --listen " + opt.listen + ": " +
                             gai_strerror(rc));
  std::string last = "no address";
  for (auto *ai = res; ai; ai = ai->ai_next) {
    Fd s(socket(ai->ai_family, ai->ai_socktype | SOCK_CLOEXEC | SOCK_NONBLOCK,
                ai->ai_protocol));
    if (s.fd < 0)
      continue;
    int one = 1;
    setsockopt(s.fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (bind(s.fd, ai->ai_addr, ai->ai_addrlen) == 0 && listen(s.fd, 16) == 0) {
      listener = std::move(s);
      break;
    }
    last = strerror(errno);
  }
  freeaddrinfo(res);
  if (listener.fd < 0)
    throw std::runtime_error("cannot listen on " + opt.listen + ": " + last);
  sockaddr_storage ss{};
  socklen_t n = sizeof ss;
  getsockname(listener.fd, reinterpret_cast<sockaddr *>(&ss), &n);
  char addr[INET6_ADDRSTRLEN]{};
  int actual = 0;
  bool loopback = false, tailnet = false;
  if (ss.ss_family == AF_INET) {
    auto *a = reinterpret_cast<sockaddr_in *>(&ss);
    inet_ntop(AF_INET, &a->sin_addr, addr, sizeof addr);
    actual = ntohs(a->sin_port);
    uint32_t ip = ntohl(a->sin_addr.s_addr);
    loopback = (ip >> 24) == 127;
    tailnet = (ip & 0xFFC00000u) == 0x64400000u; // 100.64.0.0/10
  } else {
    auto *a = reinterpret_cast<sockaddr_in6 *>(&ss);
    inet_ntop(AF_INET6, &a->sin6_addr, addr, sizeof addr);
    actual = ntohs(a->sin6_port);
    loopback = IN6_IS_ADDR_LOOPBACK(&a->sin6_addr);
    tailnet = addr[0] == 'f' && addr[1] == 'd' && addr[2] == '7' && addr[3] == 'a';
  }
  std::string shown = ss.ss_family == AF_INET6 ? "[" + std::string(addr) + "]" : addr;
  std::cout << "side2 phone bridge: listening on ws://" << shown << ":" << actual
            << "/v1 (daemon " << opt.socket << ")" << std::endl;
  if (!loopback && !tailnet)
    std::cerr << "side2 phone bridge: warning: " << shown
              << " is not loopback or Tailscale; traffic is plain ws:// — keep it "
                 "on a trusted network or put TLS in front\n";
}

void Server::accept_all() {
  for (;;) {
    sockaddr_storage ss{};
    socklen_t n = sizeof ss;
    int fd = accept4(listener.fd, reinterpret_cast<sockaddr *>(&ss), &n,
                     SOCK_CLOEXEC | SOCK_NONBLOCK);
    if (fd < 0) {
      if (errno == EINTR)
        continue;
      return; // EAGAIN or transient error
    }
    if (conns.size() >= max_clients) {
      const char busy[] = "HTTP/1.1 503 Service Unavailable\r\nContent-Length: "
                          "0\r\nConnection: close\r\n\r\n";
      (void)!send(fd, busy, sizeof busy - 1, MSG_NOSIGNAL);
      close(fd);
      continue;
    }
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    auto c = std::make_unique<Conn>();
    c->cid = next_cid++;
    c->tcp = Fd(fd);
    by_fd[fd] = c->cid;
    watch(fd, EPOLLIN | EPOLLRDHUP, EPOLL_CTL_ADD);
    conns.emplace(c->cid, std::move(c));
  }
}

void Server::http_reply(Conn &c, const std::string &status,
                        const std::string &body, const std::string &extra) {
  c.out += "HTTP/1.1 " + status + "\r\n" + extra +
           "Content-Type: text/plain; charset=utf-8\r\nContent-Length: " +
           std::to_string(body.size()) + "\r\nConnection: close\r\n\r\n" + body;
  c.close_after_flush = true;
}

void Server::handle_http(Conn &c) {
  auto end = c.in.find("\r\n\r\n");
  if (end == c.in.npos) {
    if (c.in.size() > max_http_header)
      http_reply(c, "431 Request Header Fields Too Large", "headers too large\n");
    return;
  }
  std::string head = c.in.substr(0, end);
  c.in.erase(0, end + 4);
  std::string method, target, version;
  std::map<std::string, std::string> headers;
  size_t pos = 0;
  bool first = true;
  while (pos <= head.size()) {
    auto eol = head.find("\r\n", pos);
    std::string line = head.substr(pos, eol == head.npos ? head.npos : eol - pos);
    if (first) {
      auto a = line.find(' '), b = line.rfind(' ');
      if (a == line.npos || b == a) {
        http_reply(c, "400 Bad Request", "bad request line\n");
        return;
      }
      method = line.substr(0, a);
      target = line.substr(a + 1, b - a - 1);
      version = line.substr(b + 1);
      first = false;
    } else if (auto colon = line.find(':'); colon != line.npos) {
      headers[lower(trim(line.substr(0, colon)))] = trim(line.substr(colon + 1));
    }
    if (eol == head.npos)
      break;
    pos = eol + 2;
  }
  // Auth first: never reveal anything (not even protocol errors) without it.
  std::string presented;
  if (auto it = headers.find("authorization"); it != headers.end()) {
    auto v = it->second;
    if (v.size() > 7 && lower(v.substr(0, 7)) == "bearer ")
      presented = trim(v.substr(7));
  }
  if (presented.empty())
    presented = query_param(target, "token");
  if (presented.empty() || !constant_time_equal(presented, token)) {
    std::cerr << "side2 phone bridge: rejected unauthenticated request\n";
    http_reply(c, "401 Unauthorized", "missing or invalid token\n",
               "WWW-Authenticate: Bearer realm=\"side2\"\r\n");
    return;
  }
  auto has = [&](const char *k) { return headers.contains(k); };
  if (method != "GET" || !has("upgrade") || lower(headers["upgrade"]) != "websocket" ||
      lower(headers["connection"]).find("upgrade") == std::string::npos ||
      !has("sec-websocket-key")) {
    http_reply(c, "400 Bad Request", "expected a WebSocket upgrade (GET /v1)\n");
    return;
  }
  if (headers["sec-websocket-version"] != "13") {
    http_reply(c, "426 Upgrade Required", "unsupported WebSocket version\n",
               "Sec-WebSocket-Version: 13\r\n");
    return;
  }
  try {
    c.daemon = connect_local(opt.socket);
  } catch (const std::exception &e) {
    http_reply(c, "503 Service Unavailable",
               std::string("side2d is not reachable: ") + e.what() + "\n");
    return;
  }
  set_nonblock(c.daemon.fd);
  by_fd[c.daemon.fd] = c.cid;
  watch(c.daemon.fd, EPOLLIN | EPOLLRDHUP, EPOLL_CTL_ADD);
  std::string extra;
  if (auto it = headers.find("sec-websocket-protocol");
      it != headers.end() && it->second.find("side2.phone.v1") != std::string::npos)
    extra = "Sec-WebSocket-Protocol: side2.phone.v1\r\n";
  c.out += "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
           "Connection: Upgrade\r\nSec-WebSocket-Accept: " +
           websocket_accept(headers["sec-websocket-key"]) + "\r\n" + extra +
           "\r\n";
  c.upgraded = true;
  start_daemon(c);
  if (!c.in.empty())
    handle_ws(c);
}

void Server::ws_send(Conn &c, uint8_t op, std::string_view payload) {
  std::string h;
  h.push_back(char(0x80 | op));
  if (payload.size() < 126) {
    h.push_back(char(payload.size()));
  } else if (payload.size() <= 0xFFFF) {
    h.push_back(char(126));
    h.push_back(char(payload.size() >> 8));
    h.push_back(char(payload.size() & 0xff));
  } else {
    h.push_back(char(127));
    for (int i = 7; i >= 0; --i)
      h.push_back(char((uint64_t(payload.size()) >> (i * 8)) & 0xff));
  }
  c.out += h;
  c.out.append(payload);
  if (c.out.size() > drop_client_at) {
    std::cerr << "side2 phone bridge: dropping slow client " << c.cid << '\n';
    drop(c);
  }
}

void Server::ws_close(Conn &c, uint16_t code, std::string_view reason) {
  std::string p;
  p.push_back(char(code >> 8));
  p.push_back(char(code & 0xff));
  p.append(reason.substr(0, 120));
  ws_send(c, 0x8, p);
  c.close_after_flush = true;
}

void Server::send_json(Conn &c, const json &j) {
  ws_send(c, 0x1, j.dump(-1, ' ', false, json::error_handler_t::replace));
}

void Server::respond(Conn &c, const std::string &type, const json &id,
                     json result) {
  json r{{"type", "response"}, {"request", type}, {"ok", true},
         {"result", std::move(result)}};
  if (!id.is_null())
    r["id"] = id;
  send_json(c, r);
}

void Server::fail(Conn &c, const std::string &type, const json &id,
                  const std::string &code, const std::string &message,
                  json result) {
  json r{{"type", "response"},
         {"request", type},
         {"ok", false},
         {"error", {{"code", code}, {"message", message}}}};
  if (!result.is_null())
    r["result"] = std::move(result);
  if (!id.is_null())
    r["id"] = id;
  send_json(c, r);
}

std::shared_ptr<Job> Server::job(Conn &c, std::string type, json id,
                                 std::vector<Message> parts,
                                 std::function<void(Job &)> done, bool soft) {
  auto j = std::make_shared<Job>();
  j->request = std::move(type);
  j->id = std::move(id);
  j->remaining = parts.size();
  j->parts.resize(parts.size());
  j->failed.assign(parts.size(), false);
  j->soft = soft;
  j->done = std::move(done);
  for (size_t i = 0; i < parts.size(); ++i) {
    uint64_t rid = ++c.seq;
    auto bytes = encode({{rid}, std::move(parts[i])});
    c.dout.insert(c.dout.end(), bytes.begin(), bytes.end());
    c.pending[rid] = {j, i};
  }
  return j;
}

void Server::send_hello(Conn &c, uint16_t version) {
  job(c, "", nullptr, {Hello{version, "side2-phone"}}, [this, &c](Job &j) {
    if (auto *w = std::get_if<Welcome>(&j.parts[0])) {
      c.hello = std::move(*w);
      return;
    }
    if (j.err_code == "version" && !c.hello_retried) {
      c.hello_retried = true; // pre-transcript daemon: fall back to rev 1
      send_hello(c, protocol_version);
      return;
    }
    ws_close(c, 1011, "side2d rejected the handshake: " + j.err_msg);
  });
}

json Server::inbox(Conn &c, Job &j, size_t ti, size_t ai, size_t pi, size_t wi) {
  std::map<uint64_t, AgentStatusUpdate> agents;
  if (auto *a = std::get_if<AgentStatusListing>(&j.parts[ai]))
    for (auto &x : a->items)
      agents[x.session_id.value] = x;
  std::map<uint64_t, json> where;
  if (auto *ws = std::get_if<WorkspaceState>(&j.parts[wi]))
    for (const auto &t : ws->tabs)
      for (const auto &n : t.nodes)
        if (!n.is_split && n.session_id.value && !where.contains(n.session_id.value))
          where[n.session_id.value] = {{"tab_id", t.tab_id.value},
                                       {"space_id", t.space_id.value},
                                       {"title", t.title},
                                       {"keep_harness", n.keep.harness}};
  json terminals = json::array();
  if (auto *tl = std::get_if<TerminalListing>(&j.parts[ti]))
    for (const auto &t : tl->terminals) {
      auto sid = t.session_id.value;
      json item{{"session_id", sid},  {"cols", t.cols},
                {"rows", t.rows},     {"alive", t.alive},
                {"exit_status", t.exit_status}, {"generation", t.generation.value}};
      auto f = c.flags.find(sid);
      bool blocked = agents.contains(sid) && agents[sid].state == AgentState::Blocked;
      item["attention"] = blocked || (f != c.flags.end() && f->second.first);
      item["unread"] = f != c.flags.end() && f->second.second;
      if (auto a = agents.find(sid); a != agents.end())
        item["agent"] = agent_json(a->second);
      if (auto w = where.find(sid); w != where.end()) {
        item["tab_id"] = w->second["tab_id"];
        item["space_id"] = w->second["space_id"];
        item["title"] = w->second["title"];
        if (!item.contains("agent") || item["agent"]["harness"] == "")
          item["harness"] = w->second["keep_harness"];
      }
      if (item.contains("agent") && item["agent"]["harness"] != "")
        item["harness"] = item["agent"]["harness"];
      terminals.push_back(std::move(item));
    }
  json questions = json::array();
  if (auto *pl = std::get_if<PromptListing>(&j.parts[pi])) {
    c.prompts.clear();
    for (const auto &p : pl->prompts) {
      c.prompts[p.prompt_id] = p;
      questions.push_back(prompt_json(p));
    }
  }
  return {{"terminals", std::move(terminals)}, {"questions", std::move(questions)}};
}

void Server::start_daemon(Conn &c) {
  send_hello(c, transcript_server_revision);
  job(c, "", nullptr,
      {TerminalList{}, AgentStatusList{}, PromptsRead{}, WorkspaceGet{}},
      [this, &c](Job &j) {
        json w = inbox(c, j, 0, 1, 2, 3);
        w["type"] = "welcome";
        w["protocol"] = 1;
        w["server"] = "side2ctl ws-serve";
        w["host"] = host_name;
        w["daemon_id"] = c.hello.daemon_id.value;
        w["daemon_revision"] = c.hello.version;
        w["sizing_policies"] = json::array({"desktop-primary", "follow-active"});
        if (auto *ws = std::get_if<WorkspaceState>(&j.parts[3])) {
          auto wj = workspace_json(*ws);
          w["active_space_id"] = wj["active_space_id"];
          w["spaces"] = wj["spaces"];
          w["tabs"] = wj["tabs"];
        } else {
          w["spaces"] = json::array();
          w["tabs"] = json::array();
        }
        c.welcomed = true;
        send_json(c, w);
      },
      true);
  rearm(c);
}

void Server::handle_ws(Conn &c) {
  while (!c.dead && !c.close_after_flush) {
    if (c.in.size() < 2)
      return;
    auto b0 = uint8_t(c.in[0]), b1 = uint8_t(c.in[1]);
    bool fin = b0 & 0x80;
    uint8_t op = b0 & 0x0f;
    if (b0 & 0x70) {
      ws_close(c, 1002, "reserved bits set");
      return;
    }
    if (!(b1 & 0x80)) {
      ws_close(c, 1002, "client frames must be masked");
      return;
    }
    uint64_t len = b1 & 0x7f;
    size_t hdr = 2;
    if (len == 126) {
      if (c.in.size() < 4)
        return;
      len = uint64_t(uint8_t(c.in[2])) << 8 | uint8_t(c.in[3]);
      hdr = 4;
    } else if (len == 127) {
      if (c.in.size() < 10)
        return;
      len = 0;
      for (int i = 0; i < 8; ++i)
        len = len << 8 | uint8_t(c.in[2 + i]);
      hdr = 10;
    }
    bool control = op & 0x8;
    if ((control && (len > 125 || !fin)) || len > max_message ||
        c.msg.size() + len > max_message) {
      ws_close(c, 1009, "message too large");
      return;
    }
    if (c.in.size() < hdr + 4 + len)
      return;
    const char *mask = c.in.data() + hdr;
    std::string payload = c.in.substr(hdr + 4, size_t(len));
    for (size_t i = 0; i < payload.size(); ++i)
      payload[i] = char(payload[i] ^ mask[i % 4]);
    c.in.erase(0, hdr + 4 + size_t(len));
    switch (op) {
    case 0x0: // continuation
      if (!c.in_msg) {
        ws_close(c, 1002, "unexpected continuation");
        return;
      }
      c.msg += payload;
      break;
    case 0x1:
      if (c.in_msg) {
        ws_close(c, 1002, "interleaved message");
        return;
      }
      c.in_msg = true;
      c.msg_op = op;
      c.msg = std::move(payload);
      break;
    case 0x2:
      ws_close(c, 1003, "binary frames are not supported; send JSON text");
      return;
    case 0x8:
      ws_close(c, 1000, "");
      return;
    case 0x9:
      ws_send(c, 0xA, payload);
      continue;
    case 0xA:
      continue;
    default:
      ws_close(c, 1002, "unknown opcode");
      return;
    }
    if (fin && c.in_msg) {
      c.in_msg = false;
      std::string text = std::move(c.msg);
      c.msg.clear();
      if (!valid_utf8(text)) {
        ws_close(c, 1007, "invalid UTF-8");
        return;
      }
      handle_json(c, text);
    }
  }
}

void Server::handle_json(Conn &c, std::string_view text) {
  json j;
  try {
    j = json::parse(text);
  } catch (const std::exception &) {
    fail(c, "", nullptr, "bad_json", "message is not valid JSON");
    return;
  }
  if (!j.is_object() || !j.contains("type") || !j["type"].is_string()) {
    fail(c, "", nullptr, "bad_request", "expected an object with a \"type\"");
    return;
  }
  std::string type = j["type"];
  json id = j.contains("id") ? j["id"] : json(nullptr);
  auto u64 = [&](const char *k, uint64_t def = 0) -> uint64_t {
    if (!j.contains(k))
      return def;
    const auto &v = j[k];
    if (v.is_number_unsigned())
      return v.get<uint64_t>();
    if (v.is_number_integer() && v.get<int64_t>() >= 0)
      return uint64_t(v.get<int64_t>());
    if (v.is_string())
      return std::stoull(v.get<std::string>());
    throw std::invalid_argument(std::string("field ") + k + " must be a number");
  };
  auto str = [&](const char *k) -> std::string {
    return j.contains(k) && j[k].is_string() ? j[k].get<std::string>() : std::string{};
  };
  auto simple = [&](Message m, std::function<json(Message &)> ok) {
    job(c, type, id, {std::move(m)}, [this, &c, ok](Job &jb) {
      if (jb.failed[0]) {
        fail(c, jb.request, jb.id, jb.err_code, jb.err_msg);
        return;
      }
      respond(c, jb.request, jb.id, ok(jb.parts[0]));
    });
  };
  auto ack = [](Message &) { return json::object(); };
  try {
    if (type == "ping") {
      respond(c, type, id, {{"pong", true}});
    } else if (type == "inbox.list") {
      job(c, type, id,
          {TerminalList{}, AgentStatusList{}, PromptsRead{}, WorkspaceGet{}},
          [this, &c](Job &jb) {
            if (jb.failed[0] || jb.failed[2]) {
              fail(c, jb.request, jb.id, jb.err_code, jb.err_msg);
              return;
            }
            respond(c, jb.request, jb.id, inbox(c, jb, 0, 1, 2, 3));
          },
          true);
    } else if (type == "workspace.get") {
      simple(WorkspaceGet{}, [](Message &m) {
        return workspace_json(std::get<WorkspaceState>(m));
      });
    } else if (type == "question.answer") {
      uint64_t pid = u64("prompt_id"), epoch = u64("prompt_epoch");
      if (!pid || !j.contains("prompt_epoch")) {
        fail(c, type, id, "bad_request", "prompt_id and prompt_epoch are required");
        return;
      }
      int32_t index;
      if (j.value("cancel", false)) {
        index = -1;
      } else if (j.contains("choice") && j["choice"].is_number_integer()) {
        index = j["choice"].get<int32_t>();
      } else if (j.contains("option_index") && j["option_index"].is_number_integer()) {
        index = j["option_index"].get<int32_t>();
      } else if (j.contains("text") && j["text"].is_string()) {
        auto it = c.prompts.find(pid);
        if (it == c.prompts.end() || it->second.prompt_epoch != epoch) {
          fail(c, type, id, "stale", "question is no longer open");
          return;
        }
        auto &opts = it->second.options;
        auto pos = std::find(opts.begin(), opts.end(), j["text"].get<std::string>());
        if (pos == opts.end()) {
          fail(c, type, id, "unknown_option", "text does not match an option");
          return;
        }
        index = int32_t(pos - opts.begin());
      } else {
        fail(c, type, id, "bad_request", "send choice (index), text or cancel");
        return;
      }
      std::string rid = str("request_id");
      if (rid.empty())
        rid = "phone-" + std::to_string(c.cid) + "-" + std::to_string(++c.answers);
      if (rid.size() > 128)
        rid.resize(128);
      job(c, type, id, {PromptAnswer{pid, epoch, rid, index}}, [this, &c](Job &jb) {
        if (jb.failed[0]) {
          fail(c, jb.request, jb.id, jb.err_code, jb.err_msg);
          return;
        }
        auto &r = std::get<PromptResult>(jb.parts[0]);
        json res{{"prompt_id", r.prompt_id},
                 {"prompt_epoch", r.prompt_epoch},
                 {"status", r.status},
                 {"option_index", r.option_index}};
        if (r.status == "answered" || r.status == "cancelled")
          respond(c, jb.request, jb.id, res);
        else // stale tap: another device answered, or the asker went away
          fail(c, jb.request, jb.id, "stale", "question already resolved (" + r.status + ")", res);
      });
    } else if (type == "terminal.attach") {
      uint64_t sid = u64("session_id");
      std::string policy = str("sizing_policy");
      if (policy.empty())
        policy = "desktop-primary";
      if (policy != "desktop-primary" && policy != "follow-active") {
        fail(c, type, id, "bad_request", "sizing_policy must be desktop-primary or follow-active");
        return;
      }
      std::vector<Message> parts{TerminalAttach{{sid}, {0}}};
      uint16_t cols = uint16_t(u64("cols")), rows = uint16_t(u64("rows"));
      if (policy == "follow-active" && cols >= 2 && rows >= 2 && cols <= 1000 && rows <= 1000)
        parts.push_back(TerminalResize{{sid}, cols, rows, uint16_t(u64("cell_w_px", 8)),
                                       uint16_t(u64("cell_h_px", 16))});
      job(c, type, id, std::move(parts), [this, &c, sid, policy](Job &jb) {
        if (jb.failed[0]) {
          fail(c, jb.request, jb.id, jb.err_code, jb.err_msg);
          return;
        }
        c.policy[sid] = policy;
        auto &f = std::get<TerminalFrame>(jb.parts[0]);
        respond(c, jb.request, jb.id,
                {{"session_id", sid}, {"sizing_policy", policy},
                 {"generation", f.generation.value}, {"cols", f.cols}, {"rows", f.rows}});
        auto snap = frame_json(f);
        snap["type"] = "terminal.snapshot"; // attach always starts a fresh view
        send_json(c, snap);
      }, true);
    } else if (type == "terminal.detach") {
      uint64_t sid = u64("session_id");
      c.policy.erase(sid);
      simple(TerminalDetach{{sid}}, ack);
    } else if (type == "terminal.input" || type == "terminal.paste") {
      uint64_t sid = u64("session_id");
      std::string text = str("text");
      if (text.empty() || text.size() > 65536) {
        fail(c, type, id, "bad_request", "text must be 1..65536 bytes");
        return;
      }
      if (type == "terminal.paste")
        simple(TerminalPaste{{sid}, std::move(text)}, ack);
      else
        simple(TerminalInputBytes{{sid}, std::move(text)}, ack);
    } else if (type == "terminal.key") {
      uint64_t sid = u64("session_id");
      uint16_t mods = parse_mods(j.contains("mods") ? j["mods"] : json(nullptr));
      auto k = key_spec(str("key"), mods & GHOSTTY_MODS_SHIFT);
      if (!k.ok) {
        fail(c, type, id, "bad_request", "unknown key: " + str("key"));
        return;
      }
      simple(TerminalKeyEvent{{sid}, k.key, 1, mods, k.utf8}, ack);
    } else if (type == "terminal.resize") {
      uint64_t sid = u64("session_id");
      auto it = c.policy.find(sid);
      if (it == c.policy.end() || it->second != "follow-active") {
        fail(c, type, id, "sizing_policy",
             "resize is only honored after terminal.attach with sizing_policy "
             "\"follow-active\"; the desktop owns the size");
        return;
      }
      auto cols = u64("cols"), rows = u64("rows");
      if (cols < 2 || rows < 2 || cols > 1000 || rows > 1000) {
        fail(c, type, id, "bad_request", "cols/rows must be 2..1000");
        return;
      }
      simple(TerminalResize{{sid}, uint16_t(cols), uint16_t(rows),
                            uint16_t(u64("cell_w_px", 8)), uint16_t(u64("cell_h_px", 16))},
             ack);
    } else if (type == "transcript.find") {
      simple(TranscriptFind{{u64("session_id")}, str("harness"), str("cwd"),
                            str("external_session_id")},
             [](Message &m) {
               auto &p = std::get<TranscriptPath>(m);
               return json{{"found", !p.path.empty()},
                           {"path", p.path},
                           {"harness", p.harness},
                           {"external_session_id", p.external_session_id}};
             });
    } else if (type == "transcript.tail") {
      std::string path = str("path");
      if (path.empty()) {
        fail(c, type, id, "bad_request", "path is required");
        return;
      }
      uint64_t offset = u64("offset");
      uint32_t max_bytes = uint32_t(std::min<uint64_t>(u64("max_bytes", 262144), max_tail_bytes));
      // >= 4 bytes so one whole UTF-8 character always fits.
      simple(TranscriptTail{path, offset, std::max<uint32_t>(4, max_bytes)},
             [](Message &m) {
               auto &ch = std::get<TranscriptChunk>(m);
               // JSON text frames carry UTF-8: never split a character. The
               // held-back bytes are re-read on the next tail.
               size_t keep = utf8_complete_prefix(ch.data);
               uint64_t next = ch.next_offset - (ch.data.size() - keep);
               ch.data.resize(keep);
               return json{{"data", ch.data},
                           {"next_offset", next},
                           {"file_size", ch.file_size},
                           {"truncated", ch.truncated}};
             });
    } else {
      fail(c, type, id, "unknown_type", "unsupported request type: " + type);
    }
  } catch (const std::exception &e) {
    fail(c, type, id, "bad_request", e.what());
  }
  rearm(c);
}

void Server::handle_push(Conn &c, Message &m) {
  if (!c.welcomed)
    return; // welcome carries the state; earlier pushes are folded into it
  std::visit(
      [&]<class T>(T &x) {
        if constexpr (std::is_same_v<T, TerminalFrame>) {
          send_json(c, frame_json(x));
        } else if constexpr (std::is_same_v<T, WorkspaceStateUpdated>) {
          auto w = workspace_json(x.state);
          w["type"] = "workspace.updated";
          send_json(c, w);
        } else if constexpr (std::is_same_v<T, TerminalStatusUpdate>) {
          c.flags[x.session_id.value] = {x.attention, x.unread};
          send_json(c, {{"type", "terminal.summary"},
                        {"session_id", x.session_id.value},
                        {"attention", x.attention},
                        {"unread", x.unread},
                        {"alive", x.alive},
                        {"exit_status", x.exit_status}});
        } else if constexpr (std::is_same_v<T, AgentStatusUpdate>) {
          json s{{"type", "terminal.summary"},
                 {"session_id", x.session_id.value},
                 {"agent", agent_json(x)}};
          if (!x.harness.empty())
            s["harness"] = x.harness;
          if (x.state == AgentState::Blocked)
            s["attention"] = true;
          send_json(c, s);
        } else if constexpr (std::is_same_v<T, TerminalExited>) {
          send_json(c, {{"type", "terminal.summary"},
                        {"session_id", x.session_id.value},
                        {"alive", false},
                        {"exit_status", x.exit_code},
                        {"term_signal", x.term_signal}});
        } else if constexpr (std::is_same_v<T, PromptOpened>) {
          c.prompts[x.prompt_id] = x;
          send_json(c, {{"type", "inbox.event"},
                        {"event", "question.opened"},
                        {"question", prompt_json(x)}});
        } else if constexpr (std::is_same_v<T, PromptResult>) {
          c.prompts.erase(x.prompt_id);
          send_json(c, {{"type", "inbox.event"},
                        {"event", "question.resolved"},
                        {"prompt_id", x.prompt_id},
                        {"prompt_epoch", x.prompt_epoch},
                        {"status", x.status},
                        {"option_index", x.option_index}});
        } else if constexpr (std::is_same_v<T, TerminalSignal>) {
          if (x.kind == SignalKind::Notification || x.kind == SignalKind::Bell)
            send_json(c, {{"type", "inbox.event"},
                          {"event", x.kind == SignalKind::Bell ? "bell" : "notification"},
                          {"session_id", x.session_id.value},
                          {"title", x.title},
                          {"body", x.body}});
        }
        // Buffers, layout, LSP, config sync: not part of Phone Protocol v1.
      },
      m);
}

void Server::handle_packet(Conn &c, Packet p) {
  if (!p.request_id.value) {
    handle_push(c, p.message);
    return;
  }
  auto it = c.pending.find(p.request_id.value);
  if (it == c.pending.end())
    return;
  auto [jb, idx] = it->second;
  c.pending.erase(it);
  if (auto *e = std::get_if<ErrorResponse>(&p.message)) {
    jb->failed[idx] = true;
    if (jb->err_code.empty()) {
      jb->err_code = error_name(e->code);
      jb->err_msg = e->message;
    }
  } else {
    jb->parts[idx] = std::move(p.message);
  }
  if (--jb->remaining == 0) {
    bool any = std::find(jb->failed.begin(), jb->failed.end(), true) != jb->failed.end();
    if (any && !jb->soft && !jb->request.empty() && jb->parts.size() > 1) {
      fail(c, jb->request, jb->id, jb->err_code, jb->err_msg);
      return;
    }
    jb->done(*jb);
  }
}

void Server::on_daemon(Conn &c, uint32_t events) {
  if (events & EPOLLOUT)
    flush_daemon(c);
  if (events & (EPOLLIN | EPOLLHUP | EPOLLRDHUP | EPOLLERR)) {
    uint8_t block[65536];
    for (;;) {
      auto n = recv(c.daemon.fd, block, sizeof block, 0);
      if (n < 0 && errno == EINTR)
        continue;
      if (n < 0 && errno == EAGAIN)
        break;
      if (n <= 0) {
        if (c.upgraded && !c.close_after_flush)
          ws_close(c, 1011, "side2d disconnected");
        epoll_ctl(ep.fd, EPOLL_CTL_DEL, c.daemon.fd, nullptr);
        by_fd.erase(c.daemon.fd);
        c.daemon = Fd{};
        break;
      }
      c.din.insert(c.din.end(), block, block + n);
      if (c.out.size() > pause_daemon_at)
        break;
    }
    size_t off = 0;
    try {
      while (c.din.size() - off >= 4) {
        auto data = std::span<const uint8_t>(c.din).subspan(off);
        size_t size = payload_size(data);
        if (data.size() < size + 4)
          break;
        auto p = decode(data.subspan(4, size));
        off += 4 + size;
        handle_packet(c, std::move(p));
        if (c.dead)
          break;
      }
    } catch (const std::exception &e) {
      ws_close(c, 1011, std::string("bad daemon frame: ") + e.what());
      off = c.din.size();
    }
    c.din.erase(c.din.begin(), c.din.begin() + std::ptrdiff_t(off));
  }
  // Backpressure: stop reading side2d while the phone is behind, so the
  // daemon coalesces terminal frames instead of us buffering them.
  c.daemon_paused = c.out.size() > pause_daemon_at;
}

void Server::flush_daemon(Conn &c) {
  while (!c.dout.empty() && c.daemon.fd >= 0) {
    auto n = send(c.daemon.fd, c.dout.data(), c.dout.size(), MSG_NOSIGNAL);
    if (n < 0 && errno == EINTR)
      continue;
    if (n < 0 && errno == EAGAIN)
      return;
    if (n <= 0) {
      ws_close(c, 1011, "side2d disconnected");
      return;
    }
    c.dout.erase(c.dout.begin(), c.dout.begin() + n);
  }
}

void Server::flush_tcp(Conn &c) {
  while (!c.out.empty()) {
    auto n = send(c.tcp.fd, c.out.data(), c.out.size(), MSG_NOSIGNAL);
    if (n < 0 && errno == EINTR)
      continue;
    if (n < 0 && errno == EAGAIN)
      break;
    if (n <= 0) {
      drop(c);
      return;
    }
    c.out.erase(0, size_t(n));
  }
  if (c.out.empty() && c.close_after_flush)
    drop(c);
  if (c.daemon_paused && c.out.size() <= pause_daemon_at / 2)
    c.daemon_paused = false;
}

void Server::on_tcp(Conn &c, uint32_t events) {
  if (events & EPOLLOUT)
    flush_tcp(c);
  if (events & (EPOLLIN | EPOLLRDHUP | EPOLLHUP | EPOLLERR)) {
    char block[65536];
    for (;;) {
      auto n = recv(c.tcp.fd, block, sizeof block, 0);
      if (n < 0 && errno == EINTR)
        continue;
      if (n < 0 && errno == EAGAIN)
        break;
      if (n <= 0) {
        drop(c);
        return;
      }
      if (!c.close_after_flush)
        c.in.append(block, size_t(n));
      if (c.in.size() > max_message + max_http_header) {
        if (c.upgraded)
          ws_close(c, 1009, "message too large");
        else
          drop(c);
        break;
      }
    }
    if (!c.upgraded)
      handle_http(c);
    else
      handle_ws(c);
  }
}

int Server::run() {
  signal(SIGPIPE, SIG_IGN);
  struct sigaction sa{};
  sa.sa_handler = on_signal;
  sigemptyset(&sa.sa_mask);
  sigaction(SIGINT, &sa, nullptr);
  sigaction(SIGTERM, &sa, nullptr);
  char hn[HOST_NAME_MAX + 1]{};
  if (gethostname(hn, sizeof hn) == 0)
    host_name = hn;
  ep = Fd(epoll_create1(EPOLL_CLOEXEC));
  sys_check(ep.fd >= 0, "epoll_create1");
  bind_listener();
  watch(listener.fd, EPOLLIN, EPOLL_CTL_ADD);
  epoll_event events[64];
  while (!g_stop) {
    int n = epoll_wait(ep.fd, events, 64, 1000);
    if (n < 0) {
      if (errno == EINTR)
        continue;
      sys_check(false, "epoll_wait");
    }
    for (int i = 0; i < n; ++i) {
      int fd = events[i].data.fd;
      if (fd == listener.fd) {
        accept_all();
        continue;
      }
      auto bf = by_fd.find(fd);
      if (bf == by_fd.end())
        continue;
      auto it = conns.find(bf->second);
      if (it == conns.end())
        continue;
      auto &c = *it->second;
      if (c.dead)
        continue;
      try {
        if (fd == c.tcp.fd)
          on_tcp(c, events[i].events);
        else if (fd == c.daemon.fd)
          on_daemon(c, events[i].events);
      } catch (const std::exception &e) {
        std::cerr << "side2 phone bridge: client " << c.cid << ": " << e.what() << '\n';
        drop(c);
      }
    }
    // Flush what the handlers queued, then reap closed connections.
    for (auto it = conns.begin(); it != conns.end();) {
      auto &c = *it->second;
      if (!c.dead) {
        flush_daemon(c);
        flush_tcp(c);
      }
      if (c.dead) {
        for (int fd : {c.tcp.fd, c.daemon.fd})
          if (fd >= 0) {
            epoll_ctl(ep.fd, EPOLL_CTL_DEL, fd, nullptr);
            by_fd.erase(fd);
          }
        it = conns.erase(it);
        continue;
      }
      rearm(c);
      ++it;
    }
  }
  std::cout << "side2 phone bridge: stopped" << std::endl;
  return 0;
}

void usage() {
  std::cerr << "usage: side2ctl ws-serve [--listen ADDR:PORT] [--token TOKEN | "
               "--token-file PATH]\n"
               "                        [--socket SIDE2D_SOCKET] [--print-token]\n"
               "  default listen 127.0.0.1:8782 (pass your Tailscale IP or "
               "0.0.0.0 explicitly)\n"
               "  default token file "
            << default_token_path() << " (created 0600 if missing)\n";
}

} // namespace

int ws_serve_main(int argc, char **argv, const std::string &socket_path) {
  Options o;
  o.socket = socket_path;
  try {
    for (int i = 0; i < argc; ++i) {
      std::string a = argv[i];
      auto value = [&]() -> std::string {
        if (i + 1 >= argc)
          throw std::runtime_error(a + " needs a value");
        return argv[++i];
      };
      if (a == "--listen")
        o.listen = value();
      else if (a == "--token")
        o.token = value();
      else if (a == "--token-file")
        o.token_file = value();
      else if (a == "--socket")
        o.socket = value();
      else if (a == "--print-token")
        o.print_token = true;
      else if (a == "--help" || a == "-h") {
        usage();
        return 0;
      } else
        throw std::runtime_error("unknown ws-serve option: " + a);
    }
    if (!o.token.empty() && !o.token_file.empty())
      throw std::runtime_error("use either --token or --token-file, not both");
    std::string token = o.token;
    if (token.empty()) {
      if (o.token_file.empty())
        o.token_file = default_token_path();
      token = load_token(o.token_file);
    } else if (token.size() < 16) {
      throw std::runtime_error("--token must be at least 16 characters");
    }
    if (o.print_token)
      std::cout << "side2 phone bridge: token " << token << std::endl;
    Server s(o, token);
    return s.run();
  } catch (const std::exception &e) {
    std::cerr << "side2ctl ws-serve: " << e.what() << '\n';
    usage();
    return 1;
  }
}

} // namespace side2::phone
