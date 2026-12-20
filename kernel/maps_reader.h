// SPDX-License-Identifier: GPL-3.0-or-later

// Finds in the text of /proc/self/maps, taken in pieces, the first mapping that ends above an
// address, is not PROT_NONE and meets [guest_lo, guest_hi).
#pragma once
#include <errno.h>
#include <sys/ioctl.h>

#include <cstddef>
#include <cstdint>
#include <cstring>

// Linux 6.11's PROCMAP_QUERY (include/uapi/linux/fs.h): an ioctl on a maps file that answers
// for one mapping, so a lookup need not read the whole text. Declared here for headers older
// than that kernel; the layout is the interface's.
#ifndef PROCMAP_QUERY
struct procmap_query {
  uint64_t size, query_flags, query_addr;
  uint64_t vma_start, vma_end, vma_flags, vma_page_size, vma_offset, inode;
  uint32_t dev_major, dev_minor, vma_name_size, build_id_size;
  uint64_t vma_name_addr, build_id_addr;
};
#define PROCMAP_QUERY _IOWR('f', 17, struct procmap_query)
#define PROCMAP_QUERY_VMA_SHARED 0x08
#define PROCMAP_QUERY_COVERING_OR_NEXT_VMA 0x10
#endif

namespace idroid::memobj {

class MapsReader {
 public:
  MapsReader(uint64_t at, uint64_t guest_lo, uint64_t guest_hi) : at_(at), glo_(guest_lo), ghi_(guest_hi) {}

  // The next `n` bytes of the text; true once the mapping is found (the fields below).
  bool take(const char* text, size_t n) {
    const char* end = text + n;
    // The line the last piece ended in.
    if (kept_) {
      const char* nl = static_cast<const char*>(memchr(text, '\n', n));
      const size_t more = nl ? static_cast<size_t>(nl - text) : n;
      keep(text, more);
      if (!nl) return false;
      const size_t len = kept_;
      kept_ = 0;
      if (line(line_, line_ + len)) return true;
      text = nl + 1;
    }
    while (text < end) {
      const char* nl = static_cast<const char*>(memchr(text, '\n', static_cast<size_t>(end - text)));
      if (!nl) {
        keep(text, static_cast<size_t>(end - text));
        return false;
      }
      if (line(text, nl)) return true;
      text = nl + 1;
    }
    return false;
  }

  // The same mapping asked of the kernel (PROCMAP_QUERY) on an open maps file: 1 found (the
  // fields below), 0 none, -1 the kernel cannot say (older than 6.11): then read the text.
  int query(int fd) {
    uint64_t addr = at_ > glo_ ? at_ : glo_;
    for (;;) {
      procmap_query q{};
      q.size = sizeof q;
      q.query_flags = PROCMAP_QUERY_COVERING_OR_NEXT_VMA;
      q.query_addr = addr;
      if (ioctl(fd, PROCMAP_QUERY, &q) != 0) return errno == ENOENT ? 0 : -1;
      if (q.vma_start >= ghi_) return 0;
      if (q.vma_end <= addr) return -1;  // (not an answer this asks for)
      if (!(q.vma_flags & 7)) {  // PROT_NONE: passed over, as in the text
        addr = q.vma_end;
        continue;
      }
      lo = q.vma_start < glo_ ? glo_ : q.vma_start;
      hi = q.vma_end;
      prot = static_cast<int>(q.vma_flags & 7);
      shared = (q.vma_flags & PROCMAP_QUERY_VMA_SHARED) != 0;
      offset = q.vma_offset;
      return 1;
    }
  }

  uint64_t lo = 0, hi = 0, offset = 0;
  int prot = 0;  // as PROT_READ 1, PROT_WRITE 2, PROT_EXEC 4
  bool shared = false;

 private:
  void keep(const char* p, size_t n) {
    const size_t room = sizeof line_ - kept_;
    if (n > room) n = room;  // (a long path's end, which nothing here reads)
    memcpy(line_ + kept_, p, n);
    kept_ += n;
  }
  static uint64_t hex(const char*& p, const char* e) {
    uint64_t v = 0;
    for (; p < e; ++p) {
      if (*p >= '0' && *p <= '9') v = v << 4 | static_cast<uint64_t>(*p - '0');
      else if (*p >= 'a' && *p <= 'f') v = v << 4 | static_cast<uint64_t>(*p - 'a' + 10);
      else break;
    }
    return v;
  }
  // "LO-HI PERM OFFSET ..."
  bool line(const char* p, const char* e) {
    const uint64_t a = hex(p, e);
    if (p == e || *p++ != '-') return false;
    const uint64_t b = hex(p, e);
    if (b <= at_ || b <= glo_ || a >= ghi_) return false;
    if (e - p < 7 || *p++ != ' ') return false;
    const char* perm = p;
    if (perm[0] == '-' && perm[1] == '-' && perm[2] == '-') return false;
    p += 5;
    lo = a < glo_ ? glo_ : a;
    hi = b;
    prot = (perm[0] == 'r' ? 1 : 0) | (perm[1] == 'w' ? 2 : 0) | (perm[2] == 'x' ? 4 : 0);
    shared = perm[3] == 's';
    offset = hex(p, e);
    return true;
  }

  const uint64_t at_, glo_, ghi_;
  char line_[256];
  size_t kept_ = 0;
};

}  // namespace idroid::memobj
