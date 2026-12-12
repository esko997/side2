#pragma once
#include "daemon/terminal.hpp"
#include "shared/io.hpp"
#include "shared/protocol.hpp"
#include <deque>
#include <memory>
#include <string>
#include <vector>

namespace side2 {

// Entrypoint for `side2d hold ...` detached terminal holder process.
int side2_hold_main(int argc, char **argv);

// Daemon-side proxy representing either an in-process Terminal (--no-holders)
// or a detached `side2d hold` process (default, survives SIGTERM & SIGKILL).
class HeldTerminal {
  std::unique_ptr<Terminal> local_; // non-null when running in-process
  std::string sock_path_;
  Bytes incoming_;
  std::deque<Bytes> outgoing_;
  size_t out_offset_{};
  uint64_t next_req_{1};
  std::deque<Message> pushes_;

  TerminalFrame screen_;
  std::deque<TerminalFrame> ring_;
  AgentStatusUpdate agent_status_;

  void init_connected_holder(Fd conn);
  Message sync_rpc(const Message &req);
  void enqueue_async(const Message &m);
  void ingest_push(Message m, std::vector<TerminalSignal> &sigs,
                   std::optional<TerminalExited> &exited,
                   bool &frame_updated, bool &agent_updated);

public:
  TerminalSummary summary;
  bool attention{}, unread{};
  Fd fd; // master PTY fd (local) or holder UNIX socket fd (held)

  explicit HeldTerminal(std::unique_ptr<Terminal> local);
  HeldTerminal(SessionId id, Fd conn, std::string sock_path);
  ~HeldTerminal();
  HeldTerminal(const HeldTerminal &) = delete;

  static std::unique_ptr<HeldTerminal>
  spawn_held(SessionId id, const TerminalCreate &args, DaemonId did,
             const std::string &daemon_sock, const std::string &holders_dir);
  static std::unique_ptr<HeldTerminal>
  reconnect_held(SessionId id, const std::string &sock_path);

  bool reconnect(bool *gone = nullptr);
  bool is_held() const { return !local_; }
  pid_t local_pid() const { return local_ ? local_->pid : -1; }
  void clear_local_pid() {
    if (local_)
      local_->pid = -1;
  }
  bool wants_write() const {
    return local_ ? local_->wants_write() : !outgoing_.empty();
  }

  // Unified API used by daemon/server.cpp
  TerminalFrame attach(Generation seen) const;
  TerminalBlocks blocks(uint32_t limit);
  ScrollbackRows history(const TerminalScrollbackRead &req);
  bool resize(const TerminalResize &req);
  void queue(std::string_view bytes);
  void paste(std::string utf8);
  void key(const TerminalKeyEvent &ev);
  void send_signal(int sig);
  void close_holder();
  void apply_agent_report(const AgentReport &r);
  void set_agent_identity(std::string harness, std::string ext_id);
  const AgentStatusUpdate &current_agent_status() const;
  const TerminalFrame &current_screen() const;

  // Event loop hooks
  struct PumpResult {
    bool frame_updated{};
    bool agent_updated{};
    bool eof{};
    std::vector<TerminalSignal> signals;
    std::optional<TerminalExited> exited;
  };
  PumpResult pump_read();
  bool has_pending_pushes() const {
    return !pushes_.empty() || !incoming_.empty();
  }
  PumpResult drain_pushes();
  bool pump_write();
  void mark_local_exited(int32_t exit_status);
};

} // namespace side2
