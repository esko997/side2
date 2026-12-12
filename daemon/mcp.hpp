#pragma once
#include "daemon/lua_daemon.hpp"
#include "shared/io.hpp"
#include <map>
namespace side2 {
class Mcp {
  using Call = std::function<Message(Message)>;
  using Emit = std::function<void(Message)>;
  using Send = std::function<void(SessionId, std::string, bool, uint64_t)>;
  using Reply = std::function<void(Message)>;
  struct Pending {
    PromptOpened prompt;
    uint64_t owner;
    Json rpc_id;
    Reply reply;
  };
  struct Answered {
    PromptResult result;
    std::string request;
  };
  DaemonId daemon;
  Call call;
  Emit emit;
  Send send_input;
  bool allow_terminal;
  EditorContext context;
  DaemonLua lua;
  uint64_t next_prompt{}, epoch{};
  std::map<uint64_t, Pending> pending;
  std::map<uint64_t, Answered> answered;
  std::map<BufferId, std::vector<Annotation>> notes;
  Json access(std::string_view, const Json &);
  Json tool(const std::string &, const Json &, SessionId caller_sid);
  Json tools() const;
  void finish(uint64_t, std::string, int, const std::string &);

public:
  Mcp(DaemonId, Call, Emit, bool, std::string, Send = {});
  void reload();
  void rpc(uint64_t owner, const std::string &wire, Reply reply) {
    rpc(owner, {}, wire, std::move(reply));
  }
  void rpc(uint64_t owner, SessionId caller_sid, const std::string &, Reply);
  PromptResult answer(const PromptAnswer &);
  PromptListing prompts() const;
  AnnotationsUpdated annotations(BufferId) const;
  void set_context(EditorContext c) { context = std::move(c); }
  void event(const Message &);
  void disconnected(uint64_t);
  void closed(BufferId id) {
    notes.erase(id);
    if (context.buffer_id == id)
      context = {};
  }
};
} // namespace side2
