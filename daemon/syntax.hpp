#pragma once
#include "shared/protocol.hpp"
#include <tree_sitter/api.h>
namespace side2 {
struct Definition {
  std::string name;
  uint32_t byte{}, line{}, column{};
};
class Syntax {
  TSParser *parser{};
  TSTree *tree{};
  const TSLanguage *language{};

public:
  Syntax() = default;
  Syntax(const Syntax &) = delete;
  ~Syntax();
  void open(const BufferSnapshot &);
  void edit(const BufferSnapshot &old, const BufferEdit &,
            const BufferSnapshot &next);
  BufferFolds folds(const BufferSnapshot &) const;
  BufferHighlights highlights(const BufferSnapshot &, uint32_t first,
                              uint32_t count) const;
  std::vector<Definition> definitions(std::string_view text) const;
  uint64_t move(const BufferSnapshot &, const BufferAstMove &) const;
  BufferRange function_range(const BufferSnapshot &,
                             const BufferAstRange &) const;
};
} // namespace side2
