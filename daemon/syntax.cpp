#include "daemon/syntax.hpp"
#include <algorithm>
#include <cctype>
#include <filesystem>
#include <string_view>
extern "C" {
const TSLanguage *tree_sitter_c(), *tree_sitter_cpp(), *tree_sitter_lua(),
    *tree_sitter_json(), *tree_sitter_markdown(), *tree_sitter_bash();
}
namespace side2 {
namespace {
const TSLanguage *detect(const std::string &path) {
  auto ext = std::filesystem::path(path).extension();
  if (ext == ".c" || ext == ".h")
    return tree_sitter_c();
  if (ext == ".cpp" || ext == ".cc" || ext == ".cxx" || ext == ".hpp" ||
      ext == ".hh")
    return tree_sitter_cpp();
  if (ext == ".lua")
    return tree_sitter_lua();
  if (ext == ".json")
    return tree_sitter_json();
  if (ext == ".md")
    return tree_sitter_markdown();
  if (ext == ".sh" || ext == ".bash")
    return tree_sitter_bash();
  return nullptr;
}
TSPoint advance_point(TSPoint point, std::string_view text) {
  for (char c : text) {
    if (c == '\n') {
      ++point.row;
      point.column = 0;
    } else
      ++point.column;
  }
  return point;
}
// Walk iteratively so heavily nested source cannot exhaust the daemon stack.
// Returning false skips a subtree, including children outside the viewport.
template <class Fn> void walk(TSNode root, Fn fn) {
  auto cur = ts_tree_cursor_new(root);
  for (;;) {
    if (fn(ts_tree_cursor_current_node(&cur)) &&
        ts_tree_cursor_goto_first_child(&cur))
      continue;
    while (!ts_tree_cursor_goto_next_sibling(&cur)) {
      if (!ts_tree_cursor_goto_parent(&cur)) {
        ts_tree_cursor_delete(&cur);
        return;
      }
    }
  }
}
TSNode field(TSNode n, std::string_view key) {
  return ts_node_child_by_field_name(n, key.data(), key.size());
}
std::optional<HighlightKind> kind(TSNode node) {
  using K = HighlightKind;
  std::string_view n = ts_node_type(node);
  if (n.find("comment") != n.npos)
    return K::Comment;
  if (n == "string" || n == "string_literal" || n == "char_literal" ||
      n == "raw_string" || n == "fenced_code_block")
    return K::String;
  if (n == "number" || n == "number_literal")
    return K::Number;
  if (n == "true" || n == "false" || n == "null" || n == "nil" ||
      n == "nullptr")
    return K::Constant;
  if (n == "primitive_type" || n == "type_identifier" ||
      n == "sized_type_specifier")
    return K::Type;
  if (n == "field_identifier" || n == "property_identifier")
    return K::Property;
  if (n == "command_name" || n == "atx_heading" || n == "setext_heading")
    return K::Function;
  auto parent = ts_node_parent(node);
  if (!ts_node_is_null(parent)) {
    if (ts_node_eq(node, field(parent, "key")))
      return K::Property;
    std::string_view pt = ts_node_type(parent);
    if ((pt == "function_declarator" &&
         ts_node_eq(node, field(parent, "declarator"))) ||
        ((pt == "function_declaration" || pt == "function_definition" ||
          pt == "function_call") &&
         ts_node_eq(node, field(parent, "name"))) ||
        (pt == "call_expression" &&
         ts_node_eq(node, field(parent, "function"))))
      return K::Function;
  }
  if (!ts_node_is_named(node) && !n.empty())
    return std::isalpha(static_cast<unsigned char>(n.front())) ? K::Keyword
                                                               : K::Operator;
  return {};
}
} // namespace
Syntax::~Syntax() {
  ts_tree_delete(tree);
  ts_parser_delete(parser);
}
void Syntax::open(const BufferSnapshot &b) {
  auto lang = detect(b.path);
  if (language == lang && (tree || !lang))
    return;
  ts_tree_delete(tree);
  tree = nullptr;
  language = lang;
  if (!lang)
    return;
  if (!parser)
    parser = ts_parser_new();
  if (!ts_parser_set_language(parser, lang))
    throw Problem(ErrorCode::Invalid, "incompatible grammar ABI");
  tree = ts_parser_parse_string(parser, nullptr, b.text.data(), b.text.size());
}
void Syntax::edit(const BufferSnapshot &old, const BufferEdit &e,
                  const BufferSnapshot &next) {
  if (!tree)
    return;
  auto start =
      advance_point({}, std::string_view(old.text).substr(0, e.start_byte));
  TSInputEdit change{
      uint32_t(e.start_byte),
      uint32_t(e.end_byte),
      uint32_t(e.start_byte + e.replacement_utf8.size()),
      start,
      advance_point(start, std::string_view(old.text).substr(
                               e.start_byte, e.end_byte - e.start_byte)),
      advance_point(start, e.replacement_utf8)};
  ts_tree_edit(tree, &change);
  auto updated =
      ts_parser_parse_string(parser, tree, next.text.data(), next.text.size());
  ts_tree_delete(tree);
  tree = updated;
}
BufferHighlights Syntax::highlights(const BufferSnapshot &b, uint32_t first,
                                    uint32_t count) const {
  BufferHighlights out{b.buffer_id, b.buffer_rev, {}};
  if (!tree || !count)
    return out;
  walk(ts_tree_root_node(tree), [&](TSNode n) {
    if (ts_node_end_point(n).row < first ||
        ts_node_start_point(n).row >= uint64_t(first) + count ||
        out.spans.size() >= 100000)
      return false;
    auto k = kind(n);
    if (k && ts_node_end_byte(n) > ts_node_start_byte(n)) {
      out.spans.push_back({ts_node_start_byte(n), ts_node_end_byte(n), *k});
      return false;
    }
    return true;
  });
  return out;
}
std::vector<Definition> Syntax::definitions(std::string_view text) const {
  std::vector<Definition> defs;
  if (tree)
    walk(ts_tree_root_node(tree), [&](TSNode n) {
      std::string_view type = ts_node_type(n);
      if (type == "function_definition" || type == "function_declaration" ||
          type == "class_specifier" || type == "struct_specifier" ||
          type == "atx_heading") {
        TSNode name = field(n, "name");
        if (type == "atx_heading")
          name = n;
        if (ts_node_is_null(name)) {
          name = field(n, "declarator");
          while (!ts_node_is_null(name)) {
            auto child = field(name, "declarator");
            if (ts_node_is_null(child))
              break;
            name = child;
          }
        }
        if (!ts_node_is_null(name)) {
          auto pos = ts_node_start_point(n);
          defs.push_back({std::string(text.substr(
                              ts_node_start_byte(name),
                              std::min(256u, ts_node_end_byte(name) -
                                                 ts_node_start_byte(name)))),
                          ts_node_start_byte(n), pos.row, pos.column});
        }
      }
      return true;
    });
  return defs;
}
uint64_t Syntax::move(const BufferSnapshot &b, const BufferAstMove &m) const {
  uint32_t pos = std::min<uint64_t>(m.cursor_byte, b.text.size());
  if (!tree)
    return pos;
  if (m.op == AstOp::PrevDef || m.op == AstOp::NextDef) {
    auto defs = definitions(b.text);
    if (m.op == AstOp::NextDef) {
      for (auto &d : defs)
        if (d.byte > pos)
          return d.byte;
    } else {
      for (auto i = defs.rbegin(); i != defs.rend(); ++i)
        if (i->byte < pos)
          return i->byte;
    }
    return pos;
  }
  auto node = ts_node_named_descendant_for_byte_range(ts_tree_root_node(tree),
                                                      pos, pos);
  if (ts_node_is_null(node))
    return pos;
  switch (m.op) {
  case AstOp::ParentNode:
    node = ts_node_parent(node);
    break;
  case AstOp::NextSibling:
    node = ts_node_next_named_sibling(node);
    break;
  case AstOp::PrevSibling:
    node = ts_node_prev_named_sibling(node);
    break;
  default:
    throw Problem(ErrorCode::Invalid, "unknown AST motion");
  }
  return ts_node_is_null(node) ? pos : ts_node_start_byte(node);
}
BufferRange Syntax::function_range(const BufferSnapshot &b,
                                   const BufferAstRange &req) const {
  BufferRange out{b.buffer_rev, 0, 0, false};
  if (!tree)
    return out;
  uint32_t pos = std::min<uint64_t>(req.cursor_byte, b.text.size());
  TSNode node = ts_node_named_descendant_for_byte_range(ts_tree_root_node(tree),
                                                        pos, pos);
  while (!ts_node_is_null(node)) {
    std::string_view t = ts_node_type(node);
    if (t == "function_definition" || t == "function_declaration" ||
        t == "lambda_expression" || t == "method_definition") {
      uint32_t s = ts_node_start_byte(node);
      uint32_t e = ts_node_end_byte(node);
      if (req.inner) {
        TSNode body = field(node, "body");
        if (!ts_node_is_null(body)) {
          s = ts_node_start_byte(body);
          e = ts_node_end_byte(body);
          if (e > s + 1 && s < b.text.size() && e <= b.text.size() &&
              b.text[s] == '{' && b.text[e - 1] == '}') {
            ++s;
            --e;
          }
        }
      }
      out.start_byte = s;
      out.end_byte = e;
      out.found = true;
      return out;
    }
    node = ts_node_parent(node);
  }
  return out;
}
} // namespace side2
