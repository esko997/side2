#pragma once
#include <cstdint>
#include <filesystem>
#include <map>
#include <string>
#include <vector>
namespace side2::ui {
struct ShaderSource {
  std::filesystem::file_time_type modified{};
  int epoch = -1;
  unsigned revision{};
  std::vector<uint32_t> spirv;
  std::string diagnostic;
};
class ShaderCache {
  std::map<std::string, ShaderSource> entries;

public:
  const ShaderSource &get(const std::string &, int reload);
};
} // namespace side2::ui
