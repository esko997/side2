#pragma once
#include "client/workspace.hpp"
#include <memory>
#include <string>
#include <vector>

namespace side2::ui {

std::string system_hostname();

struct HostSpec {
  std::string id;
  std::string label;
  std::string ssh;
  std::vector<std::string> cmd; // optional direct bridge command (e.g. testing)
  bool auto_connect = true;
};

enum class HostStatus { Connected, Connecting, Reconnecting, Disconnected };

struct HostInfo {
  std::string id;
  std::string label;
  std::string ssh;
  std::string error;
  HostStatus status{HostStatus::Disconnected};
  bool active{};
  size_t spaces{};
};

class HostManager {
  struct Remote {
    HostSpec spec;
    Fd stderr_fd;
    HostStatus status{HostStatus::Disconnected};
    std::string error;
    std::unique_ptr<Workspace> ws;
    int backoff_ms{1000};
    uint64_t next_retry_ns{};
    std::mutex pending_mu;
    bool attempt_done{};
    std::unique_ptr<Workspace> pending_ws;
    std::string pending_error;
    std::thread connector;
    ~Remote();
    void join_connector();
  };

  Workspace &local_ws;
  std::function<void()> wake_ui;
  std::function<void(Workspace &)> on_active_changed;
  std::string current_id{"local"};
  std::string local_label;
  std::vector<std::unique_ptr<Remote>> remotes;

  Remote *find(const std::string &id);
  void start_connect(Remote &r);
  static int next_backoff(int current_ms);

public:
  HostManager(Workspace &local, std::function<void()> wake,
              std::function<void(Workspace &)> on_switch);
  ~HostManager();

  void add(HostSpec spec);
  void remove(const std::string &id);
  bool select(const std::string &id);
  void reconnect(const std::string &id);
  void notify_disconnect(const std::string &id, const std::string &reason);
  int tick(); // drains connected remotes & manages nonblocking reconnects

  Workspace &active();
  Workspace *workspace_for(const std::string &id);
  const std::string &active_id() const { return current_id; }
  void set_local_label(std::string label);
  std::string active_label() const;
  std::vector<HostInfo> list() const;
};

} // namespace side2::ui
