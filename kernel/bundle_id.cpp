// SPDX-License-Identifier: GPL-3.0-or-later
// The binary property list layout read here (32-byte trailer, offset table, object markers)
// is the widely documented "bplist00" format.
#include "bundle_id.h"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstdint>
#include <cstring>
#include <string>
#include <string_view>
#include <vector>

namespace idroid::bundle {
namespace {

uint64_t be(const unsigned char* p, size_t n) {
  uint64_t v = 0;
  for (size_t i = 0; i < n; ++i) v = v << 8 | p[i];
  return v;
}

struct BPlist {
  const unsigned char* d;
  size_t len;
  size_t off_size, ref_size;
  uint64_t count, table;

  bool offset(uint64_t obj, size_t* out) const {
    if (obj >= count) return false;
    uint64_t at = table + obj * off_size;
    if (at + off_size > len) return false;
    uint64_t o = be(d + at, off_size);
    if (o >= table) return false;
    *out = static_cast<size_t>(o);
    return true;
  }
  // An object's length: the low nibble, or an int object after it when that is 0xF.
  bool length(size_t at, size_t* n, size_t* body) const {
    uint8_t low = d[at] & 0x0F;
    if (low != 0x0F) {
      *n = low;
      *body = at + 1;
      return true;
    }
    if (at + 2 > len || (d[at + 1] & 0xF0) != 0x10) return false;
    size_t w = size_t{1} << (d[at + 1] & 0x0F);
    if (w > 8 || at + 2 + w > len) return false;
    *n = static_cast<size_t>(be(d + at + 2, w));
    *body = at + 2 + w;
    return true;
  }
  // An ASCII string object (marker 0x5N).
  bool ascii(uint64_t obj, const char** s, size_t* n) const {
    size_t at, body;
    if (!offset(obj, &at) || (d[at] & 0xF0) != 0x50 || !length(at, n, &body)) return false;
    if (body + *n > table) return false;
    *s = reinterpret_cast<const char*>(d + body);
    return true;
  }
};

bool bplist_string(const unsigned char* d, size_t len, const char* key, char* out, size_t out_len) {
  if (len < 8 + 32) return false;
  const unsigned char* t = d + len - 32;
  BPlist b{d, len, t[6], t[7], be(t + 8, 8), be(t + 24, 8)};
  uint64_t top = be(t + 16, 8);
  if (b.off_size < 1 || b.off_size > 8 || b.ref_size < 1 || b.ref_size > 8 || b.table > len - 32 ||
      b.count > (len - 32 - b.table) / b.off_size)
    return false;
  size_t at, n, body;
  if (!b.offset(top, &at) || (d[at] & 0xF0) != 0xD0 || !b.length(at, &n, &body)) return false;
  if (body + 2 * n * b.ref_size > b.table) return false;
  size_t klen = strlen(key);
  for (size_t i = 0; i < n; ++i) {
    const char* k;
    size_t kn;
    if (!b.ascii(be(d + body + i * b.ref_size, b.ref_size), &k, &kn) || kn != klen || memcmp(k, key, klen))
      continue;
    const char* v;
    size_t vn;
    if (!b.ascii(be(d + body + (n + i) * b.ref_size, b.ref_size), &v, &vn) || vn + 1 > out_len) return false;
    memcpy(out, v, vn);
    out[vn] = 0;
    return true;
  }
  return false;
}

// XML: the <string> right after the first <key>KEY</key>. An Info.plist names its own
// identifier before any nested dictionary could (Xcode writes top-level keys sorted, and
// those of a nested one inside their parent's entry).
bool xml_string(const unsigned char* data, size_t len, const char* key, char* out, size_t out_len) {
  std::string_view s(reinterpret_cast<const char*>(data), len);
  std::string k = std::string("<key>") + key + "</key>";
  size_t p = s.find(k);
  if (p == std::string_view::npos) return false;
  p += k.size();
  while (p < s.size() && (s[p] == ' ' || s[p] == '\t' || s[p] == '\r' || s[p] == '\n')) ++p;
  if (s.compare(p, 8, "<string>") != 0) return false;
  p += 8;
  size_t e = s.find("</string>", p);
  if (e == std::string_view::npos || e - p + 1 > out_len) return false;
  for (size_t i = p; i < e; ++i)
    if (static_cast<unsigned char>(s[i]) >= 0x80 || s[i] == '<' || s[i] == '&') return false;
  memcpy(out, s.data() + p, e - p);
  out[e - p] = 0;
  return true;
}

}  // namespace

bool plist_string(const unsigned char* data, size_t len, const char* key, char* out, size_t out_len) {
  if (!out_len) return false;
  if (len >= 8 && !memcmp(data, "bplist00", 8)) return bplist_string(data, len, key, out, out_len);
  return xml_string(data, len, key, out, out_len);
}

bool executable_bundle_id(const char* exe, char* out, size_t out_len) {
  const char* slash = strrchr(exe, '/');
  if (!slash) return false;
  size_t dir = static_cast<size_t>(slash - exe);
  auto ends = [&](const char* ext) {
    size_t n = strlen(ext);
    return dir > n && !memcmp(exe + dir - n, ext, n);
  };
  if (!ends(".app") && !ends(".appex")) return false;
  std::string plist(exe, dir);
  plist += "/Info.plist";
  int fd = open(plist.c_str(), O_RDONLY | O_CLOEXEC);
  if (fd < 0) return false;
  struct stat st;
  if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > (1 << 20)) {
    close(fd);
    return false;
  }
  std::vector<unsigned char> buf(static_cast<size_t>(st.st_size));
  size_t got = 0;
  while (got < buf.size()) {
    ssize_t r = read(fd, buf.data() + got, buf.size() - got);
    if (r <= 0) break;
    got += static_cast<size_t>(r);
  }
  close(fd);
  return got == buf.size() && plist_string(buf.data(), got, "CFBundleIdentifier", out, out_len);
}

}  // namespace idroid::bundle
