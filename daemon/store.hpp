#pragma once
#include "daemon/syntax.hpp"
#include "shared/io.hpp"
#include <condition_variable>
#include <deque>
#include <map>
#include <mutex>
#include <thread>

namespace side2 {
class Store {
  std::string dir;
  Fd lock;
  std::map<BufferId, BufferSnapshot> buffers;
  struct History {
    std::deque<HistoryDelta> undo, redo;
    BufferRev content, saved;
    std::vector<size_t> lines;
    void remember(HistoryDelta);
    void index(std::string_view);
    void splice(const BufferEdit &);
  };
  std::map<BufferId, Syntax> trees;
  std::map<BufferId, History> histories;
  void snapshot(BufferSnapshot);
  void apply_edit(const BufferEdit &, BufferSnapshot);
  uint64_t next_id{1};
  uint64_t next_space{1}, next_tab{1};
  LayoutSnapshot layout_;
  WorkspaceState workspace_;
  std::map<BufferId, std::vector<ProposalCreated>> pending;
  uint64_t next_proposal{1};
  void shift(const BufferEdit &);
  void save_workspace();

  Fd journal_fd;
  std::mutex journal_mu;
  std::condition_variable journal_cv;
  bool journal_dirty{};
  bool journal_stop{};
  size_t journal_bytes_since_compact{};
  std::thread journal_worker;
  void open_journal_fd();
  void start_journal_worker();
  void flush_journal();
  void append(const Message &);
  void recover(int journal_fd);
  void compact();

public:
  ~Store();
  const Syntax &syntax(BufferId id) const {
    get(id);
    return trees.at(id);
  }
  static std::string disk_text(const std::string &);
  ProposalCreated propose(BufferProposeDiff);
  bool has_proposals(BufferId id) const {
    auto i = pending.find(id);
    return i != pending.end() && !i->second.empty();
  }
  ProposalListing listing(BufferId) const;
  std::optional<BufferUpdated> resolve(const BufferResolveHunk &);
  void clear_disk_proposals(BufferId);
  void reload_disk(const DiskReload &, bool persist = true);
  explicit Store(std::string directory);
  const BufferSnapshot &open_buffer(const std::string &path);
  const BufferSnapshot &get(BufferId) const;
  std::vector<BufferSummary> list() const;
  BufferEditResult edit(const BufferEdit &);
  BufferOffset set_cursor(const BufferSetCursor &);
  const BufferSnapshot &step(BufferId, BufferRev, bool redo,
                             bool persist = true);
  BufferOffset position(const BufferPosition &) const;
  const BufferSnapshot &save(const BufferSave &);
  void close_buffer(BufferId);
  const LayoutSnapshot &layout() const { return layout_; }
  void layout_set(const std::string &);
  const WorkspaceState &workspace() const { return workspace_; }
  SpaceState space_create(const SpaceCreate &);
  SpaceState space_update(const SpaceUpdate &);
  void space_delete(SpaceId);
  const WorkspaceState &space_select(SpaceId);
  TabState tab_create(const TabCreate &);
  TabState tab_update(const TabUpdate &);
  SpaceState tab_reorder(const TabReorder &);
  void tab_close(TabId);
  SpaceState tab_select(const TabSelect &);
  bool register_terminal_session(const TerminalSessionRegister &);
};
} // namespace side2
