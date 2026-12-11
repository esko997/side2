#pragma once
#include "shared/io.hpp"
#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <mutex>
#include <set>
#include <thread>
namespace side2::ui {
class Workspace {
  Fd socket;
  pid_t bridge_pid{-1};
  mutable std::mutex mutex;
  std::condition_variable changed;
  std::deque<Packet> packets;
  std::string failure;
  std::thread reader;
  uint64_t serial{};
  std::function<void()> wake_ui;
  bool wake_pending{};
  std::set<SessionId> waiting_for_exit;
  void forget_terminal(SessionId);
  void remove_exited_terminal(SessionId);
  void init_connection();
  void read_loop();
  void apply(Message &);
  void frame(TerminalFrame);

public:
  std::set<SessionId> subscribed, unread, attention;
  std::map<SessionId, TerminalFrame> screens;
  std::map<SessionId, TerminalStatusUpdate> statuses;
  std::map<SessionId, AgentStatusUpdate> agent_statuses;
  std::map<BufferId, BufferSnapshot> buffers;
  WorkspaceState space_state;
  std::vector<TerminalSummary> sessions();
  Welcome welcome;
  TerminalFrame screen;
  BufferSnapshot buffer;
  BufferDiagnostics diagnostics;
  std::vector<PromptOpened> prompts;
  AnnotationsUpdated annotations;
  std::optional<NavigateEditor> navigation;
  std::optional<EditorContext> last_context;
  ProposalListing proposals;
  LayoutSnapshot layout;
  std::vector<Row> history;
  uint32_t scroll{};
  std::string focus = "editor", notice;
  bool refresh_buffer{};
  bool terminal_exited{};
  explicit Workspace(const std::string &path, std::function<void()> wake);
  explicit Workspace(Fd connected_fd, std::function<void()> wake,
                     pid_t child_pid = -1);
  ~Workspace();
  bool healthy() const;
  std::string error_text() const;
  Message request(Message);
  void drain();
  void refresh_workspace();
  bool kill_terminal(SessionId sid, int sig = 0);
  void terminal(SessionId); // zero creates
  SessionId terminal_create(const std::string &cwd,
                            const std::vector<std::string> &argv,
                            uint16_t cols = 80, uint16_t rows = 24);
  const TerminalFrame *screen_for(SessionId);
  const BufferSnapshot *buffer_for(BufferId);
  void clear_flags(SessionId);
  void open(BufferId, const std::string &path = {});
  void edit(size_t start, size_t end, std::string replacement, size_t cursor);
  void set_cursor(size_t cursor);
  void paste_terminal(SessionId, std::string utf8);
  void save(std::string path);
  void scroll_terminal(int lines);
  void resize(int cols, int rows, int cw, int ch);
  void resize_session(SessionId, int cols, int rows, int cw, int ch);
  void claim_terminal_resize(SessionId id = {});

private:
  struct SentResize {
    uint16_t cols{}, rows{}, cw{}, ch{};
    bool operator==(const SentResize &) const = default;
  };
  uint16_t last_cw{}, last_ch{};
  std::map<SessionId, SentResize> last_sent_resize;
};
} // namespace side2::ui
