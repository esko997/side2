#include "daemon/mcp.hpp"
#include "daemon/agent_status.hpp"
#include "daemon/search.hpp"
#include <filesystem>
#include <iostream>
#include <sys/random.h>
namespace side2 {
namespace {
Json object() { return Json::object(); }
Json array() { return Json::array(); }
Json result(const Json &data, bool failed = false) {
  auto structured = data.is_object() ? data : Json{{"value", data}};
  return {{"content",
           Json::array({{{"type", "text"}, {"text", structured.dump()}}})},
          {"structuredContent", structured},
          {"isError", failed}};
}
McpResponse response(const Json &id, const Json &data, bool error = false) {
  return {
      Json{{"jsonrpc", "2.0"}, {"id", id}, {error ? "error" : "result", data}}
          .dump()};
}
Json prompt_json(const PromptOpened &p) {
  return {{"daemon_id", std::to_string(p.daemon_id.value)},
          {"session_id", p.session_id.value},
          {"prompt_id", p.prompt_id},
          {"prompt_epoch", p.prompt_epoch},
          {"question", p.question},
          {"options", p.options}};
}
bool boundary(const std::string &s, uint64_t p) {
  return p <= s.size() && (p == s.size() || (uint8_t(s[p]) & 192) != 128);
}
std::string row_text(const Row &row) {
  std::string s;
  for (auto &cell : row.cells) {
    if (cell.wide >= 2)
      continue;
    if (cell.grapheme.empty())
      s += ' ';
    else
      for (auto cp : cell.grapheme) {
        if (cp <= 127)
          s += char(cp);
        else {
          unsigned n = cp <= 2047 ? 1 : cp <= 65535 ? 2 : 3;
          s += char((n == 1 ? 192 : n == 2 ? 224 : 240) | (cp >> (6 * n)));
          while (n--)
            s += char(128 | ((cp >> (6 * n)) & 63));
        }
      }
  }
  while (!s.empty() && s.back() == ' ')
    s.pop_back();
  return s;
}
Json schema(std::string name, std::string description, Json props,
            Json required = array()) {
  Json def = {{"type", "object"},
              {"properties", std::move(props)},
              {"additionalProperties", false}};
  if (!required.empty())
    def["required"] = required;
  return {{"name", name}, {"description", description}, {"inputSchema", def}};
}
Json builtin_specs() {
  Json num = {{"type", "integer"}, {"minimum", 0}}, str = {{"type", "string"}},
       flag = {{"type", "boolean"}};
  Json edits = {
      {"type", "array"},
      {"minItems", 1},
      {"items",
       {{"type", "object"},
        {"properties",
         {{"start_byte", num}, {"end_byte", num}, {"replacement_utf8", str}}},
        {"required", {"start_byte", "end_byte", "replacement_utf8"}}}}};
  return Json::array(
      {schema("side2_read_buffer",
              "Read a UTF-8 byte range or the active selection and its current "
              "revision.",
              {{"buffer_id", num}, {"start_byte", num}, {"end_byte", num}}),
       schema("side2_propose_edit",
              "Submit ordered byte-range replacements for inline review.",
              {{"buffer_id", num},
               {"base_rev", num},
               {"label", str},
               {"hunks", edits}},
              {"buffer_id", "base_rev", "label", "hunks"}),
       schema("side2_workspace_context",
              "Inspect desktop focus, buffers, diagnostics and bounded git "
              "status.",
              object()),
       schema("side2_navigate",
              "Open a path at a one-based line and Unicode column; optionally "
              "highlight through end_byte.",
              {{"path", str}, {"line", num}, {"col", num}, {"end_byte", num}},
              {"path"}),
       schema("side2_ask_user",
              "Ask one structured question. The call completes when answered "
              "or cancelled.",
              {{"question", str},
               {"options",
                {{"type", "array"},
                 {"minItems", 1},
                 {"maxItems", 9},
                 {"items", str}}},
               {"session_id", num}},
              {"question", "options"}),
       schema(
           "side2_annotate", "Set a line note. Pass clear=true to remove it.",
           {{"buffer_id", num}, {"line", num}, {"text", str}, {"clear", flag}},
           {"buffer_id", "line"}),
       schema(
           "side2_terminal_read",
           "Read recent terminal output when enabled by the daemon operator.",
           {{"session_id", num}, {"max_rows", num}}, {"session_id"}),
       schema("side2_list_terminals",
              "List SIDE2 terminal sessions, their space/tab metadata, and "
              "live agent status.",
              object()),
       schema("side2_terminal_send",
              "Send UTF-8 text or input bytes to a SIDE2 terminal session. Set "
              "submit=true to append Enter (CR). Set safe=true to refuse "
              "sending when the target agent is blocked, unknown, or exited "
              "(unless force=true).",
              {{"session_id", num},
               {"text", str},
               {"submit", flag},
               {"safe", flag},
               {"force", flag}},
              {"session_id", "text"}),
       schema("side2_register_session",
              "Register an agent harness session/conversation ID on a SIDE2 "
              "terminal tab for crash/reboot resume.",
              {{"session_id", num},
               {"harness", str},
               {"external_session_id", str},
               {"cwd", str}},
              {"harness", "external_session_id"})});
}
} // namespace
Mcp::Mcp(DaemonId id, Call call, Emit emit, bool allow, std::string file,
         Send send_input)
    : daemon(id), call(std::move(call)), emit(std::move(emit)),
      send_input(std::move(send_input)), allow_terminal(allow),
      lua(std::move(file),
          [this](auto op, auto &args) { return access(op, args); }) {
  uint32_t nonce;
  sys_check(getrandom(&nonce, sizeof nonce, 0) == sizeof nonce, "prompt epoch");
  epoch = nonce;
  try {
    lua.reload();
  } catch (const std::exception &e) {
    std::cerr << "daemon Lua: " << e.what() << '\n';
  }
}
void Mcp::reload() {
  lua.reload();
  emit(McpNotification{
      R"({"jsonrpc":"2.0","method":"notifications/tools/list_changed"})"});
}
Json Mcp::tools() const {
  auto out = builtin_specs();
  for (auto &spec : lua.list(false))
    out.push_back(spec);
  return out;
}
PromptListing Mcp::prompts() const {
  PromptListing out;
  for (auto &[id, p] : pending)
    out.prompts.push_back(p.prompt);
  return out;
}
AnnotationsUpdated Mcp::annotations(BufferId id) const {
  auto i = notes.find(id);
  return {id, i == notes.end() ? std::vector<Annotation>{} : i->second};
}
Json Mcp::access(std::string_view op, const Json &arg) {
  Json values = array();
  if (op == "buffers") {
    auto list = std::get<BufferListing>(call(BufferList{}));
    for (auto &b : list.buffers)
      values.push_back({{"buffer_id", b.buffer_id.value},
                        {"path", b.path},
                        {"dirty", b.dirty},
                        {"buffer_rev", b.buffer_rev.value}});
  } else if (op == "terminals") {
    auto list = std::get<TerminalListing>(call(TerminalList{}));
    for (auto &t : list.terminals)
      values.push_back(
          {{"session_id", t.session_id.value}, {"alive", t.alive}});
  } else if (op == "prompts") {
    for (auto &[_, p] : pending)
      values.push_back(prompt_json(p.prompt));
  } else {
    BufferId id{arg.is_number() ? arg.get<uint64_t>()
                                : context.buffer_id.value};
    if (op == "proposals") {
      auto list = std::get<ProposalListing>(call(BufferListProposals{id}));
      for (auto &p : list.proposals) {
        Json hunks = array();
        for (auto &h : p.hunks)
          hunks.push_back({{"start_byte", h.start_byte},
                           {"end_byte", h.end_byte},
                           {"replacement_utf8", h.replacement_utf8},
                           {"index", h.index}});
        values.push_back({{"proposal_id", p.proposal_id},
                          {"label", p.label},
                          {"hunks", hunks}});
      }
    } else if (op == "diagnostics" && id.value) {
      auto list = std::get<BufferDiagnostics>(call(DiagnosticsRead{id}));
      for (auto &d : list.items)
        values.push_back({{"line", d.line},
                          {"col", d.col},
                          {"end_line", d.end_line},
                          {"end_col", d.end_col},
                          {"severity", d.severity},
                          {"message", d.message}});
    }
  }
  return values;
}
Json Mcp::tool(const std::string &name, const Json &a, SessionId caller_sid) {
  BufferId id{a.value("buffer_id", context.buffer_id.value)};
  if (name == "side2_read_buffer") {
    auto b = std::get<BufferSnapshot>(call(BufferGet{id}));
    uint64_t start = 0, end = 0;
    if (context.buffer_id == id && boundary(b.text, context.selection_start) &&
        boundary(b.text, context.selection_end) &&
        context.selection_start <= context.selection_end) {
      start = context.selection_start;
      end = context.selection_end;
    }
    Json selection = {{"start_byte", start}, {"end_byte", end}};
    if (start == end) {
      start = 0;
      end = b.text.size();
    }
    start = a.value("start_byte", start);
    end = a.value("end_byte", end);
    if (!boundary(b.text, start) || !boundary(b.text, end) || end < start)
      throw Problem(ErrorCode::Invalid, "invalid UTF-8 slice");
    end = std::min<uint64_t>(end, start + 256 * 1024);
    while (!boundary(b.text, end))
      --end;
    return {{"buffer_id", id.value},
            {"path", b.path},
            {"text", b.text.substr(start, end - start)},
            {"slice",
             {{"start_byte", start},
              {"end_byte", end},
              {"total_bytes", b.text.size()}}},
            {"buffer_rev", b.buffer_rev.value},
            {"dirty", b.dirty},
            {"cursor_byte_offset", b.cursor_byte_offset},
            {"selection", selection}};
  }
  if (name == "side2_propose_edit") {
    BufferProposeDiff req{
        id, {a.at("base_rev").get<uint64_t>()}, a.at("label"), {}};
    for (auto &h : a.at("hunks"))
      req.hunks.push_back(
          {h.at("start_byte"), h.at("end_byte"), h.at("replacement_utf8")});
    auto p = std::get<ProposalCreated>(call(std::move(req)));
    return {{"proposal_id", p.proposal_id}, {"hunks", p.hunks.size()}};
  }
  if (name == "side2_workspace_context") {
    auto dir = std::filesystem::current_path().string();
    std::string path;
    uint64_t cursor = 0;
    if (context.buffer_id.value) {
      auto b = std::get<BufferSnapshot>(call(BufferGet{context.buffer_id}));
      path = b.path;
      cursor = b.cursor_byte_offset;
      if (!path.empty())
        dir = std::filesystem::path(path).parent_path();
    }
    const char *args[] = {"git",
                          "--no-optional-locks",
                          "-C",
                          dir.c_str(),
                          "status",
                          "--porcelain=v1",
                          "--untracked-files=normal",
                          nullptr};
    auto git = capture_command(args, 50).value_or("");
    git.resize(std::min<size_t>(git.size(), 8192));
    if (!valid_utf8(git))
      git = "(non-UTF-8 paths)";
    return {{"window_id", context.window_id},
            {"focus", context.focus},
            {"buffer_id", context.buffer_id.value},
            {"session_id", context.session_id.value},
            {"path", path},
            {"cursor_byte_offset", cursor},
            {"buffers", access("buffers", nullptr)},
            {"diagnostics", access("diagnostics", nullptr)},
            {"git_status", git}};
  }
  if (name == "side2_navigate") {
    auto b = std::get<BufferSnapshot>(call(BufferOpen{a.at("path")}));
    auto p = std::get<BufferOffset>(call(
        BufferPosition{b.buffer_id, a.value("line", 1u), a.value("col", 1u)}));
    uint64_t end = a.value("end_byte", p.offset);
    if (!boundary(b.text, end) || end < p.offset)
      throw Problem(ErrorCode::Invalid, "invalid highlight end");
    auto ok = std::get<BufferEditResult>(
        call(BufferEdit{b.buffer_id, p.buffer_rev, 0, 0, "", p.offset}));
    if (!ok.ok)
      throw Problem(ErrorCode::RevisionConflict, "navigation revision changed");
    emit(NavigateEditor{b.buffer_id, p.offset, end});
    return {{"buffer_id", b.buffer_id.value}, {"cursor_byte_offset", p.offset}};
  }
  if (name == "side2_annotate") {
    auto b = std::get<BufferSnapshot>(call(BufferGet{id}));
    uint32_t line = a.at("line");
    auto text = a.value("text", std::string());
    if (!line || line > 1 + std::count(b.text.begin(), b.text.end(), '\n') ||
        text.size() > 512)
      throw Problem(ErrorCode::Invalid, "invalid annotation line or note");
    auto &items = notes[id];
    std::erase_if(items, [&](auto &v) { return v.line == line; });
    if (!a.value("clear", false)) {
      if (items.size() >= 256)
        throw Problem(ErrorCode::Limit, "annotation limit");
      items.push_back({line, text});
    }
    emit(annotations(id));
    return {{"count", items.size()}};
  }
  if (name == "side2_terminal_read") {
    if (!allow_terminal)
      throw std::runtime_error("permission_denied");
    SessionId sid{a.at("session_id")};
    auto n = std::clamp(a.value("max_rows", 32u), 1u, 128u);
    auto screen = std::get<TerminalFrame>(call(TerminalAttach{sid, {}}));
    auto count =
        std::get<ScrollbackRows>(call(TerminalScrollbackRead{sid, 0, 1})).total;
    auto history = std::get<ScrollbackRows>(call(
        TerminalScrollbackRead{sid, uint32_t(count > n ? count - n : 0), n}));
    auto commands = std::get<TerminalBlocks>(call(TerminalBlocksRead{sid, 64}));
    Json visible = array(), scroll = array(), blocks = array();
    for (auto &r : screen.changed)
      visible.push_back(row_text(r));
    for (auto &r : history.rows)
      scroll.push_back(row_text(r));
    for (auto &c : commands.blocks)
      blocks.push_back(
          {{"complete", c.complete},
           {"exit_code", c.has_exit_code ? Json(c.exit_code) : Json(nullptr)},
           {"row", c.command_row_hint}});
    return {{"session_id", sid.value},
            {"visible_lines", visible},
            {"scrollback", scroll},
            {"blocks", blocks}};
  }
  if (name == "side2_list_terminals") {
    auto list = std::get<TerminalListing>(call(TerminalList{}));
    auto agents = std::get<AgentStatusListing>(call(AgentStatusList{}));
    auto ws = std::get<WorkspaceState>(call(WorkspaceGet{}));
    std::map<SessionId, AgentStatusUpdate> status_map;
    for (const auto &ag : agents.items)
      status_map[ag.session_id] = ag;
    std::map<SpaceId, const SpaceState *> space_map;
    for (const auto &sp : ws.spaces)
      space_map[sp.space_id] = &sp;
    struct TermLoc {
      SpaceId space_id;
      std::string space_name;
      TabId tab_id;
      std::string tab_title;
      std::string cwd;
      std::string template_name;
    };
    std::map<SessionId, TermLoc> loc_map;
    for (const auto &tab : ws.tabs) {
      auto sp_it = space_map.find(tab.space_id);
      std::string sp_name = sp_it != space_map.end() ? sp_it->second->name : "";
      std::string sp_cwd = sp_it != space_map.end() ? sp_it->second->cwd : "";
      for (const auto &node : tab.nodes) {
        if (!node.is_split && node.kind == PaneKind::Terminal &&
            node.session_id.value) {
          loc_map[node.session_id] = {
              tab.space_id,
              sp_name,
              tab.tab_id,
              tab.title,
              node.keep.cwd.empty() ? sp_cwd : node.keep.cwd,
              node.keep.template_name};
        }
      }
    }
    Json out = array();
    for (const auto &t : list.terminals) {
      Json item = {{"session_id", t.session_id.value},
                   {"cols", t.cols},
                   {"rows", t.rows},
                   {"alive", t.alive},
                   {"exit_status", t.exit_status}};
      if (auto it = loc_map.find(t.session_id); it != loc_map.end()) {
        item["space_id"] = it->second.space_id.value;
        item["space_name"] = it->second.space_name;
        item["tab_id"] = it->second.tab_id.value;
        item["tab_title"] = it->second.tab_title;
        item["cwd"] = it->second.cwd;
        if (!it->second.template_name.empty())
          item["template"] = it->second.template_name;
      }
      if (auto it = status_map.find(t.session_id); it != status_map.end()) {
        item["agent_status"] = {
            {"state", agent_state_name(it->second.state)},
            {"harness", it->second.harness},
            {"external_session_id", it->second.external_session_id},
            {"source", it->second.source},
            {"detail", it->second.detail}};
      } else {
        item["agent_status"] = {{"state", t.alive ? "unknown" : "exited"},
                                {"harness", ""},
                                {"external_session_id", ""},
                                {"source", ""},
                                {"detail", ""}};
      }
      out.push_back(std::move(item));
    }
    return {{"focused_session_id", context.session_id.value},
            {"terminals", std::move(out)}};
  }
  if (name == "side2_terminal_send") {
    SessionId sid{a.at("session_id").get<uint64_t>()};
    if (!sid.value)
      throw Problem(ErrorCode::Invalid, "missing session_id");
    std::string text = a.at("text").get<std::string>();
    if (!valid_utf8(text) || text.size() > 65536)
      throw Problem(ErrorCode::Invalid, "invalid or oversized terminal text");
    bool submit = a.value("submit", false);
    bool safe = a.value("safe", false);
    bool force = a.value("force", false);
    if (safe && !force) {
      auto agents = std::get<AgentStatusListing>(call(AgentStatusList{}));
      AgentState st = AgentState::Unknown;
      for (const auto &ag : agents.items) {
        if (ag.session_id == sid) {
          st = ag.state;
          break;
        }
      }
      if (st == AgentState::Blocked || st == AgentState::Unknown ||
          st == AgentState::Exited) {
        throw Problem(ErrorCode::Invalid,
                      "refusing safe send to session " +
                          std::to_string(sid.value) + " in state " +
                          agent_state_name(st));
      }
    }
    bool append_cr = submit && (text.empty() || text.back() != '\r');
    if (send_input) {
      // Queue per-session so rapid submit=true sends never interleave their
      // body and delayed Enter writes.
      send_input(sid, text, append_cr, 60);
      return {{"session_id", sid.value},
              {"bytes_sent", text.size() + (append_cr ? 1 : 0)},
              {"submitted", submit}};
    }
    std::string payload = text;
    if (append_cr)
      payload.push_back('\r');
    call(TerminalInputBytes{sid, payload});
    return {{"session_id", sid.value},
            {"bytes_sent", payload.size()},
            {"submitted", submit}};
  }
  if (name == "side2_register_session") {
    uint64_t default_sid =
        caller_sid.value ? caller_sid.value : context.session_id.value;
    SessionId sid{a.value("session_id", default_sid)};
    if (!sid.value)
      throw Problem(ErrorCode::Invalid, "missing session_id");
    call(TerminalSessionRegister{sid, a.at("harness"),
                                 a.at("external_session_id"),
                                 a.value("cwd", std::string())});
    return {{"session_id", sid.value},
            {"harness", a.at("harness")},
            {"external_session_id", a.at("external_session_id")}};
  }
  return lua.call(false, name, a);
}
void Mcp::finish(uint64_t id, std::string status, int choice,
                 const std::string &request) {
  auto p = std::move(pending.at(id));
  pending.erase(id);
  PromptResult r{id, p.prompt.prompt_epoch, status, choice};
  answered[id] = {r, request};
  if (answered.size() > 1024)
    answered.erase(answered.begin());
  emit(r);
  auto data = prompt_json(p.prompt);
  data["status"] = status;
  data["option_index"] = choice;
  if (choice >= 0)
    data["answer"] = p.prompt.options.at(choice);
  p.reply(response(p.rpc_id, result(data, status != "answered")));
}
PromptResult Mcp::answer(const PromptAnswer &a) {
  if (a.request_id.empty() || a.request_id.size() > 128)
    throw Problem(ErrorCode::Invalid, "invalid answer request_id");
  if (auto i = answered.find(a.prompt_id);
      i != answered.end() && i->second.result.prompt_epoch == a.prompt_epoch &&
      i->second.request == a.request_id)
    return i->second.result;
  auto it = pending.find(a.prompt_id);
  if (it == pending.end() || it->second.prompt.prompt_epoch != a.prompt_epoch)
    return {a.prompt_id, a.prompt_epoch, "already_resolved", -1};
  if (a.option_index < -1 ||
      a.option_index >= int(it->second.prompt.options.size()))
    throw Problem(ErrorCode::Invalid, "invalid option index");
  finish(a.prompt_id, a.option_index < 0 ? "cancelled" : "answered",
         a.option_index, a.request_id);
  return answered.at(a.prompt_id).result;
}
void Mcp::disconnected(uint64_t owner) {
  std::vector<uint64_t> ids;
  for (auto &[id, p] : pending)
    if (p.owner == owner)
      ids.push_back(id);
  for (auto id : ids)
    finish(id, "disconnected", -1, "");
}
void Mcp::event(const Message &m) {
  if (auto b = std::get_if<BufferUpdated>(&m))
    lua.event("buffer_updated", {{"buffer_id", b->buffer_id.value},
                                 {"buffer_rev", b->buffer_rev.value}});
  else if (auto s = std::get_if<TerminalSignal>(&m))
    lua.event("terminal_signal", {{"session_id", s->session_id.value},
                                  {"kind", int(s->kind)},
                                  {"generation", s->generation.value}});
  else if (auto p = std::get_if<PromptOpened>(&m))
    lua.event("prompt_created", prompt_json(*p));
}
void Mcp::rpc(uint64_t owner, SessionId caller_sid, const std::string &wire,
              Reply reply) {
  Json id = nullptr;
  bool tool_call = false;
  try {
    auto j = Json::parse(wire);
    if (!j.is_object() || j.value("jsonrpc", "") != "2.0" ||
        !j.contains("method")) {
      reply(response(id, {{"code", -32600}, {"message", "Invalid Request"}},
                     true));
      return;
    }
    auto method = j.at("method").get<std::string>();
    auto params = j.value("params", object());
    if (!j.contains("id")) {
      if (method == "notifications/cancelled" && params.contains("requestId")) {
        for (auto &[key, p] : pending)
          if (p.owner == owner && p.rpc_id == params["requestId"]) {
            finish(key, "cancelled", -1, "");
            break;
          }
      }
      reply(Ack{});
      return;
    }
    id = j.at("id");
    Json data;
    if (method == "initialize") {
      auto version = params.value("protocolVersion", "2025-06-18");
      if (version != "2024-11-05" && version != "2025-03-26" &&
          version != "2025-06-18")
        version = "2025-06-18";
      data = {{"protocolVersion", version},
              {"serverInfo", {{"name", "side2d"}, {"version", "1"}}},
              {"capabilities",
               {{"tools", {{"listChanged", true}}}, {"resources", object()}}}};
    } else if (method == "ping")
      data = object();
    else if (method == "tools/list")
      data = {{"tools", tools()}};
    else if (method == "resources/list")
      data = {{"resources", lua.list(true)}};
    else if (method == "resources/read") {
      auto uri = params.at("uri").get<std::string>();
      auto value = lua.call(true, uri, params);
      data = {{"contents", Json::array({{{"uri", uri},
                                         {"text", value.is_string()
                                                      ? value.get<std::string>()
                                                      : value.dump()}}})}};
    } else if (method == "tools/call") {
      tool_call = true;
      auto name = params.at("name").get<std::string>();
      auto args = params.value("arguments", object());
      if (name == "side2_ask_user") {
        auto question = args.at("question").get<std::string>();
        auto options = args.at("options").get<std::vector<std::string>>();
        if (question.empty() || question.size() > 4096 || options.empty() ||
            options.size() > 9 || pending.size() >= 64)
          throw Problem(ErrorCode::Invalid, "invalid question or option count");
        for (auto &o : options)
          if (o.empty() || o.size() > 512)
            throw Problem(ErrorCode::Invalid, "invalid option");
        uint64_t default_sid =
            caller_sid.value ? caller_sid.value : context.session_id.value;
        SessionId sid{args.value("session_id", default_sid)};
        if (sid.value) {
          auto terms = std::get<TerminalListing>(call(TerminalList{}));
          if (std::none_of(terms.terminals.begin(), terms.terminals.end(),
                           [&](auto &t) { return t.session_id == sid; }))
            throw Problem(ErrorCode::Missing, "unknown session");
        }
        PromptOpened p{daemon, sid, ++next_prompt, ++epoch, question, options};
        pending.emplace(p.prompt_id, Pending{p, owner, id, reply});
        emit(p);
        return;
      }
      data = result(tool(name, args, caller_sid));
    } else {
      reply(response(id, {{"code", -32601}, {"message", "Method not found"}},
                     true));
      return;
    }
    reply(response(id, data));
  } catch (const Json::parse_error &) {
    reply(response(nullptr, {{"code", -32700}, {"message", "Parse error"}},
                   true));
  } catch (const std::exception &e) {
    if (tool_call) {
      auto p = dynamic_cast<const Problem *>(&e);
      auto code = p && p->code == ErrorCode::RevisionConflict
                      ? "revision_conflict"
                  : std::string_view(e.what()) == "permission_denied"
                      ? "permission_denied"
                      : "tool_error";
      reply(
          response(id, result({{"error", code}, {"message", e.what()}}, true)));
    } else
      reply(response(id, {{"code", -32602}, {"message", e.what()}}, true));
  }
}
} // namespace side2
