#include "client/gfx/shader_cache.hpp"
#include <fstream>
#include <iterator>
#include <stdexcept>
#ifdef SIDE2_SHADERC
#include <shaderc/shaderc.hpp>
#else
#include "shared/io.hpp"
#include <spawn.h>
#include <sys/mman.h>
#include <sys/wait.h>
extern char **environ;
#endif
namespace side2::ui {
namespace {
std::vector<uint32_t> compile(const std::string &path) {
#ifdef SIDE2_SHADERC
  std::ifstream in(path, std::ios::binary);
  if (!in)
    throw std::runtime_error("cannot open " + path);
  std::string text{std::istreambuf_iterator<char>(in), {}};
  shaderc::Compiler compiler;
  auto result =
      compiler.CompileGlslToSpv(text, shaderc_fragment_shader, path.c_str());
  if (result.GetCompilationStatus() != shaderc_compilation_status_success)
    throw std::runtime_error(result.GetErrorMessage());
  return {result.cbegin(), result.cend()};
#else
  Fd out(memfd_create("side2-spirv", MFD_CLOEXEC)),
      err(memfd_create("side2-glsl", MFD_CLOEXEC));
  sys_check(out.fd >= 0 && err.fd >= 0, "shader compiler buffers");
  posix_spawn_file_actions_t actions;
  posix_spawn_file_actions_init(&actions);
  posix_spawn_file_actions_adddup2(&actions, out.fd, 1);
  posix_spawn_file_actions_adddup2(&actions, err.fd, 2);
  const char *args[] = {SIDE2_GLSLC, "-fshader-stage=frag", "-o",
                        "-",         path.c_str(),          nullptr};
  pid_t pid;
  int rc = posix_spawn(&pid, args[0], &actions, nullptr,
                       const_cast<char **>(args), environ);
  posix_spawn_file_actions_destroy(&actions);
  if (rc)
    throw std::runtime_error("unable to start glslc");
  int status{};
  while (waitpid(pid, &status, 0) < 0) {
    if (errno != EINTR)
      throw std::runtime_error("glslc wait failed");
  }
  if (status) {
    char msg[4096];
    auto n = pread(err.fd, msg, sizeof msg, 0);
    throw std::runtime_error(n > 0 ? std::string(msg, n)
                                   : "GLSL compilation failed");
  }
  auto n = lseek(out.fd, 0, SEEK_END);
  if (n <= 0 || n % 4)
    throw std::runtime_error("invalid glslc output");
  std::vector<uint32_t> words(n / 4);
  if (pread(out.fd, words.data(), n, 0) != n)
    throw std::runtime_error("incomplete SPIR-V");
  return words;
#endif
}
} // namespace
const ShaderSource &ShaderCache::get(const std::string &path, int epoch) {
  auto source = std::filesystem::path(path);
  if (source.is_relative() && !std::filesystem::exists(source))
    source =
        std::filesystem::read_symlink("/proc/self/exe").parent_path() / source;
  auto &s = entries[source.string()];
  std::error_code ec;
  auto m = std::filesystem::last_write_time(source, ec);
  if (s.epoch != epoch || s.modified != m) {
    s.epoch = epoch;
    s.modified = m;
    try {
      s.spirv = compile(source.string());
      ++s.revision;
      s.diagnostic.clear();
    } catch (const std::exception &e) {
      s.diagnostic = e.what();
    }
  }
  return s;
}
} // namespace side2::ui
