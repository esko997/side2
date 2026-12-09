#pragma once
#include "daemon/syntax.hpp"
#include "shared/io.hpp"
#include <deque>
#include <map>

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
  LayoutSnapshot layout_;
  void append(const Message &);
  void recover(int journal_fd);
  void compact();

public:
  const Syntax &syntax(BufferId id) const {
    get(id);
    return trees.at(id);
  }
  explicit Store(std::string directory);
  const BufferSnapshot &open_buffer(const std::string &path);
  const BufferSnapshot &get(BufferId) const;
  std::vector<BufferSummary> list() const;
  BufferEditResult edit(const BufferEdit &);
  const BufferSnapshot &step(BufferId, BufferRev, bool redo,
                             bool persist = true);
  BufferOffset position(const BufferPosition &) const;
  const BufferSnapshot &save(const BufferSave &);
  void close_buffer(BufferId);
  const LayoutSnapshot &layout() const { return layout_; }
  void layout_set(const std::string &);
};
} // namespace side2
