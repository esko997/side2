#include "shared/protocol.hpp"
#include <bit>
#include <limits>
#include <type_traits>

namespace side2 {
namespace {
[[noreturn]] void malformed() {
  throw Problem(ErrorCode::Invalid, "malformed IPC payload");
}
struct Writer {
  Bytes out;
  void room(size_t n) {
    if (n > max_frame + 4 - out.size())
      throw Problem(ErrorCode::Limit, "IPC payload too large");
  }
  template <class T> void put(const T &v) {
    if constexpr (std::is_same_v<T, bool>)
      put(uint8_t(v));
    else if constexpr (std::is_enum_v<T>)
      put(static_cast<std::underlying_type_t<T>>(v));
    else if constexpr (std::is_integral_v<T>) {
      room(sizeof(T));
      auto u = static_cast<std::make_unsigned_t<T>>(v);
      for (size_t i = sizeof(T); i; --i)
        out.push_back(uint8_t(u >> ((i - 1) * 8)));
    } else if constexpr (requires { v.fields(); }) {
      std::apply([this](const auto &...f) { (put(f), ...); }, v.fields());
    } else if constexpr (requires { v.has_value(); }) {
      put(v.has_value());
      if (v)
        put(*v);
    } else {
      if (v.size() > max_frame)
        throw Problem(ErrorCode::Limit, "field too large");
      put(uint32_t(v.size()));
      if constexpr (std::is_same_v<T, std::string>) {
        room(v.size());
        out.insert(out.end(), v.begin(), v.end());
      } else
        for (const auto &item : v)
          put(item);
    }
  }
};
struct Reader {
  std::span<const uint8_t> in;
  template <class T> void get(T &v) {
    if constexpr (std::is_same_v<T, bool>) {
      uint8_t b;
      get(b);
      if (b > 1)
        malformed();
      v = b;
    } else if constexpr (std::is_enum_v<T>) {
      std::underlying_type_t<T> n;
      get(n);
      v = static_cast<T>(n);
    } else if constexpr (std::is_integral_v<T>) {
      if (in.size() < sizeof(T))
        malformed();
      std::make_unsigned_t<T> u{};
      for (size_t i = 0; i < sizeof(T); ++i)
        u = (u << 8) | in[i];
      v = std::bit_cast<T>(u);
      in = in.subspan(sizeof(T));
    } else if constexpr (requires { v.fields(); }) {
      std::apply([this](auto &...f) { (get(f), ...); }, v.fields());
    } else if constexpr (requires { v.has_value(); }) {
      bool present;
      get(present);
      if (present)
        get(v.emplace());
      else
        v.reset();
    } else {
      uint32_t n;
      get(n);
      if (n > in.size())
        malformed();
      if constexpr (std::is_same_v<T, std::string>) {
        v.assign(reinterpret_cast<const char *>(in.data()), n);
        in = in.subspan(n);
      } else {
        if (n > 1'000'000)
          malformed();
        for (uint32_t i = 0; i < n; i++)
          get(v.emplace_back());
      }
    }
  }
  template <size_t I = 0> void body(uint16_t op, Message &msg) {
    if constexpr (I == std::variant_size_v<Message>)
      malformed();
    else if (op == I)
      get(msg.emplace<I>());
    else
      body<I + 1>(op, msg);
  }
};
} // namespace
Bytes encode(const Packet &packet) {
  Writer w;
  w.put(uint32_t(0));
  w.put(uint16_t(packet.message.index()));
  w.put(packet.request_id);
  std::visit([&](const auto &v) { w.put(v); }, packet.message);
  auto n = uint32_t(w.out.size() - 4);
  for (unsigned i = 0; i < 4; i++)
    w.out[i] = n >> (24 - i * 8);
  return std::move(w.out);
}
uint32_t payload_size(std::span<const uint8_t> p) {
  Reader r{p};
  uint32_t n;
  r.get(n);
  if (n < 10 || n > max_frame)
    throw Problem(ErrorCode::Limit, "invalid frame length");
  return n;
}
Packet decode(std::span<const uint8_t> p) {
  if (p.size() > max_frame)
    malformed();
  Reader r{p};
  Packet packet;
  uint16_t op;
  r.get(op);
  r.get(packet.request_id);
  r.body(op, packet.message);
  if (!r.in.empty())
    malformed();
  return packet;
}
bool valid_utf8(std::string_view text) {
  for (size_t i = 0; i < text.size();) {
    unsigned b = uint8_t(text[i++]);
    if (b < 128)
      continue;
    unsigned n, min, cp;
    if (b >= 0xc2 && b <= 0xdf) {
      n = 1;
      min = 128;
      cp = b & 31;
    } else if (b >= 0xe0 && b <= 0xef) {
      n = 2;
      min = 2048;
      cp = b & 15;
    } else if (b >= 0xf0 && b <= 0xf4) {
      n = 3;
      min = 65536;
      cp = b & 7;
    } else
      return false;
    if (n > text.size() - i)
      return false;
    while (n--) {
      b = uint8_t(text[i++]);
      if ((b & 192) != 128)
        return false;
      cp = (cp << 6) | (b & 63);
    }
    if (cp < min || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff))
      return false;
  }
  return true;
}
} // namespace side2
