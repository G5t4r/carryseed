// SPDX-License-Identifier: GPL-3.0-or-later

// What mach_vm_region answers from: the reader of /proc/self/maps (kernel/maps_reader.h) against a
// plain sscanf of each line, with the text cut anywhere, and the notes of memory ikernel made
// (kernel/region_notes.h) against a model that keeps every page. What the two answer
// together is in memobjtest.cpp.
#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <atomic>
#include <cstdio>
#include <random>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "../../kernel/maps_reader.h"
#include "../../kernel/region_notes.h"

using namespace idroid::memobj;

namespace {

constexpr uint64_t kLo = 0x100000000ull, kHi = 0x7000000000ull;
int g_fails;

void check(bool ok, const char* what) {
  printf("  %-60s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) ++g_fails;
}

struct Region {
  bool found = false;
  uint64_t lo = 0, hi = 0, offset = 0;
  int prot = 0;
  bool shared = false;
  bool operator==(const Region&) const = default;
};

// The same question by the book.
Region plain(const std::vector<std::string>& lines, uint64_t at) {
  for (const auto& l : lines) {
    unsigned long long a = 0, b = 0, o = 0;
    char perm[8] = {};
    if (sscanf(l.c_str(), "%llx-%llx %7s %llx", &a, &b, perm, &o) != 4) continue;
    if (b <= at || b <= kLo || a >= kHi) continue;
    if (perm[0] == '-' && perm[1] == '-' && perm[2] == '-') continue;
    return {true, a < kLo ? kLo : a, b, o,
            (perm[0] == 'r' ? 1 : 0) | (perm[1] == 'w' ? 2 : 0) | (perm[2] == 'x' ? 4 : 0), perm[3] == 's'};
  }
  return {};
}

// Through the reader, in pieces of 1 to `piece` bytes (0: all at once).
Region read_in_pieces(const std::string& text, uint64_t at, std::mt19937& g, size_t piece) {
  MapsReader m(at, kLo, kHi);
  for (size_t i = 0; i < text.size();) {
    size_t n = text.size() - i;
    if (piece && n > piece) n = 1 + g() % piece;
    if (m.take(text.data() + i, n)) return {true, m.lo, m.hi, m.offset, m.prot, m.shared};
    i += n;
  }
  return {};
}

void test_reader() {
  std::mt19937 g(7);
  const char* perms[] = {"rw-p", "r--p", "r-xp", "---p", "rw-s", "---s", "-w-p"};
  bool same = true;
  for (int round = 0; round < 30; ++round) {
    std::vector<std::string> lines;
    std::string text;
    std::vector<uint64_t> at{0, kLo, kHi, ~0ull};
    uint64_t a = round % 2 ? 0x10000 : kLo - 0x4000;
    for (int i = 0, n = 1 + static_cast<int>(g() % 120); i < n; ++i) {
      if (g() % 3 == 0) a += (1 + g() % 64) * 4096ull;
      if (g() % 40 == 0) a += 0x100000000ull;
      const uint64_t b = a + (1 + g() % 64) * 4096ull;
      const std::string path = g() % 3 ? "" : std::string(g() % 600, 'x');  // longer than the line kept
      char l[900];
      snprintf(l, sizeof l, "%08llx-%08llx %s %08x fe:01 %u    %s\n", static_cast<unsigned long long>(a),
               static_cast<unsigned long long>(b), perms[g() % 7], static_cast<unsigned>(g() % 1000) * 4096,
               static_cast<unsigned>(g() % 99999), path.c_str());
      lines.push_back(l);
      text += l;
      at.insert(at.end(), {a, b - 1, b});
      a = b;
    }
    for (uint64_t w : at)
      for (size_t piece : {size_t{0}, size_t{4096}, size_t{97}, size_t{3}})
        same = same && plain(lines, w) == read_in_pieces(text, w, g, piece);
  }
  check(same, "the reader finds what sscanf of each line finds");
}

// The kernel's answer (PROCMAP_QUERY) against the reader of the text, on this process's own
// mappings, a PROT_NONE one between others among them. Skipped on a kernel older than 6.11.
void test_query() {
  const size_t page = static_cast<size_t>(sysconf(_SC_PAGESIZE));
  char* m = static_cast<char*>(mmap(nullptr, 6 * page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0));
  mprotect(m + page, page, PROT_NONE);
  mprotect(m + 2 * page, page, PROT_READ);
  mprotect(m + 3 * page, page, PROT_READ | PROT_EXEC);
  char* sh = static_cast<char*>(mmap(nullptr, page, PROT_READ, MAP_SHARED | MAP_ANONYMOUS, -1, 0));
  // Everything read and asked with nothing mapped or unmapped meanwhile: no allocation below.
  static char text[1 << 20];
  static uint64_t ats[64];
  int nat = 0;
  for (uint64_t a : {uint64_t{0}, uint64_t(uintptr_t(m)) - 1})
    ats[nat++] = a;
  for (int i = 0; i <= 6; ++i) ats[nat++] = uint64_t(uintptr_t(m)) + i * page, ats[nat++] = uint64_t(uintptr_t(m)) + i * page + 5;
  ats[nat++] = uint64_t(uintptr_t(sh));
  ats[nat++] = uint64_t(uintptr_t(&text));
  ats[nat++] = ~uint64_t{0} - 1;
  const int fd = open("/proc/self/maps", O_RDONLY | O_CLOEXEC);
  size_t len = 0;
  for (ssize_t got; (got = read(fd, text + len, sizeof text - len)) > 0;) len += static_cast<size_t>(got);
  bool same = true, asked = true;
  for (int i = 0; i < nat && asked; ++i) {
    MapsReader q(ats[i], 0, ~uint64_t{0}), t(ats[i], 0, ~uint64_t{0});
    const int got = q.query(fd);
    if (got < 0) { asked = false; break; }
    const bool found = t.take(text, len);
    same = same && (got == 1) == found &&
           (!found || (q.lo == t.lo && q.hi == t.hi && q.offset == t.offset && q.prot == t.prot && q.shared == t.shared));
  }
  close(fd);
  munmap(m, 6 * page);
  munmap(sh, page);
  if (!asked) { printf("  skipped: the kernel has no PROCMAP_QUERY\n"); return; }
  check(same, "the kernel's answer is the text's");
}

void test_notes() {
  std::mt19937 g(11);
  RegionNotes notes;
  std::set<uint64_t> model;  // every page a note may speak of
  bool right = true, parted = true;
  int answered = 0;
  for (int i = 0; i < 30000; ++i) {
    const uint64_t lo = g() % 4000, hi = lo + 1 + g() % 40;
    switch (g() % 4) {
      case 0:
        notes.add(lo, hi);
        for (uint64_t x = lo; x < hi; ++x) model.insert(x);
        break;
      case 1:
        notes.forget(lo, hi);
        for (uint64_t x = lo; x < hi; ++x) model.erase(x);
        break;
      default: {
        uint64_t a, b;
        if (notes.find(lo, &a, &b)) {
          ++answered;
          right = right && a <= lo && lo < b;
          for (uint64_t x = a; x < b; ++x) right = right && model.count(x);
          break;
        }
        // The rest of a mapping that covers everything: it holds lo, and no page of a note.
        a = 0, b = 5000;
        notes.clip(lo, &a, &b);
        parted = parted && a <= lo && lo < b;
        uint64_t c, d;
        for (uint64_t x = a; x < b; ++x) parted = parted && !notes.find(x, &c, &d);
        parted = parted && (a == 0 || notes.find(a - 1, &c, &d)) && (b == 5000 || notes.find(b, &c, &d));
      }
    }
  }
  check(right && answered > 1000, "a note never speaks of memory that went or changed");
  check(parted, "what lies between notes ends where they begin");
  notes.reset(false);
  uint64_t a, b;
  bool none = true;
  for (uint64_t x = 0; x < 4100; ++x) none = none && !notes.find(x, &a, &b);
  check(none, "a new program starts without notes");
}

void test_threads() {
  RegionNotes notes;
  std::atomic<bool> right{true};
  std::vector<std::thread> threads;
  for (unsigned k = 0; k < 4; ++k)
    threads.emplace_back([&, k] {
      std::mt19937 g(k);
      for (int i = 0; i < 20000; ++i) {
        const uint64_t lo = k * 1000ull + g() % 900 + 1;
        uint64_t a, b;
        notes.add(lo, lo + 5);
        if (notes.find(lo, &a, &b) && !(a == lo && b == lo + 5)) right = false;
        notes.forget(lo, lo + 5);
        if (notes.find(lo, &a, &b)) right = false;
      }
    });
  for (auto& t : threads) t.join();
  check(right, "four threads at once");
}

}  // namespace

int main() {
  printf("regiontest:\n");
  test_reader();
  test_query();
  test_notes();
  test_threads();
  printf("regiontest: %s\n", g_fails ? "FAILED" : "all ok");
  return g_fails ? 1 : 0;
}
