// SPDX-License-Identifier: GPL-3.0-or-later

// The parts of the crash report writer (crashreport.cpp) that touch nothing of the process:
// an append-only JSON writer over a fixed buffer, the text forms of a UUID and of a time, the
// signal tables, and what a report needs of a Mach-O image's header. Nothing here allocates,
// locks or calls the C library's stdio, as the writer runs in the signal handler of a process
// that is ending. Kept in a header so that tests/host/crashreporttest.cpp runs it on any machine.
//
// Origins of the names and layouts:
//   - Mach-O (mach_header_64, load_command, segment_command_64, section_64, uuid_command,
//     LC_SEGMENT_64 0x19, LC_UUID 0x1b, CPU_SUBTYPE_ARM64E 2): the public <mach-o/loader.h> and
//     <mach/machine.h>.
//   - Signal numbers and their default actions: Darwin's public <sys/signal.h> and signal(3).
//   - Exception names and codes (EXC_BAD_ACCESS 1 ..., KERN_INVALID_ADDRESS 1,
//     KERN_PROTECTION_FAILURE 2, EXC_ARM_DA_ALIGN 0x101): the public <mach/exception_types.h>,
//     <mach/kern_return.h> and <mach/arm/exception.h>.
//   - Exit reason namespaces (OS_REASON_*): the public <sys/reason.h>.
#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>

#include "macho.h"

namespace idroid::crashreport {

// ---- JSON -------------------------------------------------------------------------------

// How many bytes of a UTF-8 sequence begin at p (1 to 4), 0 where the bytes are not one
// (a stray continuation byte, an overlong form, a surrogate, a value past U+10FFFF, a cut).
inline size_t utf8_sequence(const unsigned char* p, size_t n) {
  if (n == 0) return 0;
  const unsigned c = p[0];
  if (c < 0x80) return 1;
  auto cont = [&](size_t i) { return i < n && (p[i] & 0xC0) == 0x80; };
  if (c >= 0xC2 && c <= 0xDF) return cont(1) ? 2 : 0;
  if (c >= 0xE0 && c <= 0xEF) {
    if (!cont(1) || !cont(2)) return 0;
    if (c == 0xE0 && p[1] < 0xA0) return 0;   // overlong
    if (c == 0xED && p[1] >= 0xA0) return 0;  // U+D800..U+DFFF
    return 3;
  }
  if (c >= 0xF0 && c <= 0xF4) {
    if (!cont(1) || !cont(2) || !cont(3)) return 0;
    if (c == 0xF0 && p[1] < 0x90) return 0;   // overlong
    if (c == 0xF4 && p[1] >= 0x90) return 0;  // past U+10FFFF
    return 4;
  }
  return 0;
}

// Appends JSON to a buffer of the caller's. With `flush` set, a full buffer is handed to it and
// begun again (a file); without, text that does not fit is dropped and ok becomes false.
// Commas are placed by the writer: key() and the values know whether one is due.
class Json {
 public:
  Json(char* buf, size_t cap, bool (*flush)(void* ctx, const char* p, size_t n) = nullptr, void* ctx = nullptr)
      : buf_(buf), cap_(cap), flush_(flush), ctx_(ctx) {}

  bool ok() const { return ok_; }
  size_t size() const { return len_; }
  // Hands what is buffered to flush. False once anything was lost.
  bool finish() {
    if (flush_ && len_) {
      if (ok_ && !flush_(ctx_, buf_, len_)) ok_ = false;
      len_ = 0;
    }
    return ok_;
  }

  void begin_object() { open('{'); }
  void end_object() { close('}'); }
  void begin_array() { open('['); }
  void end_array() { close(']'); }

  void key(const char* k) {
    separate();
    quoted(k, strlen(k));
    put(':');
    after_key_ = true;
  }
  void string(const char* s) { string(s, strlen(s)); }
  void string(const char* s, size_t n) {
    separate();
    quoted(s, n);
  }
  void number(uint64_t v) {
    separate();
    char t[24];
    size_t n = 0;
    do {
      t[n++] = static_cast<char>('0' + v % 10);
      v /= 10;
    } while (v);
    while (n) put(t[--n]);
  }
  void number_signed(int64_t v) {
    if (v >= 0) return number(static_cast<uint64_t>(v));
    separate();
    put('-');
    after_key_ = true;  // (the digits belong to this value)
    number(~static_cast<uint64_t>(v) + 1);
  }
  void boolean(bool b) {
    separate();
    raw(b ? "true" : "false");
  }
  // A line break between two documents (an .ips file is a header object, then the body).
  void newline() { put('\n'); }

  void field(const char* k, const char* s) { key(k); string(s); }
  void field(const char* k, uint64_t v) { key(k); number(v); }
  void field_bool(const char* k, bool b) { key(k); boolean(b); }

 private:
  void put(char c) {
    if (len_ == cap_) {
      if (!flush_ || !ok_ || !flush_(ctx_, buf_, len_)) {
        ok_ = false;
        if (!flush_) return;
      }
      len_ = 0;
    }
    buf_[len_++] = c;
  }
  void raw(const char* s) {
    while (*s) put(*s++);
  }
  // A comma before a value or key that follows another in its array or object.
  void separate() {
    if (after_key_) {
      after_key_ = false;
      return;
    }
    if (depth_ > 0) {
      if (used_[depth_ - 1]) put(',');
      used_[depth_ - 1] = true;
    }
  }
  void open(char c) {
    separate();
    put(c);
    if (depth_ < kMaxDepth) used_[depth_] = false;
    else ok_ = false;
    ++depth_;
  }
  void close(char c) {
    if (depth_ > 0) --depth_;
    put(c);
  }
  void quoted(const char* s, size_t n) {
    static const char kHex[] = "0123456789abcdef";
    const auto* p = reinterpret_cast<const unsigned char*>(s);
    put('"');
    for (size_t i = 0; i < n;) {
      const unsigned char c = p[i];
      if (c == '"' || c == '\\') {
        put('\\');
        put(static_cast<char>(c));
        ++i;
      } else if (c == '\n') {
        raw("\\n"), ++i;
      } else if (c == '\t') {
        raw("\\t"), ++i;
      } else if (c == '\r') {
        raw("\\r"), ++i;
      } else if (c < 0x20 || c == 0x7f) {
        raw("\\u00");
        put(kHex[c >> 4]);
        put(kHex[c & 15]);
        ++i;
      } else if (c < 0x80) {
        put(static_cast<char>(c));
        ++i;
      } else if (size_t k = utf8_sequence(p + i, n - i)) {
        for (size_t j = 0; j < k; ++j) put(static_cast<char>(p[i + j]));
        i += k;
      } else {
        raw("\\ufffd");  // not UTF-8: the replacement character, so that the file stays JSON
        ++i;
      }
    }
    put('"');
  }

  static constexpr int kMaxDepth = 16;
  char* buf_;
  size_t cap_, len_ = 0;
  bool (*flush_)(void*, const char*, size_t);
  void* ctx_;
  bool ok_ = true, after_key_ = false;
  int depth_ = 0;
  bool used_[kMaxDepth] = {};
};

// ---- Small text forms ---------------------------------------------------------------------

// "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx" (36 characters and a NUL).
inline void format_uuid(const uint8_t uuid[16], char out[37], bool upper = false) {
  const char* hex = upper ? "0123456789ABCDEF" : "0123456789abcdef";
  size_t n = 0;
  for (int i = 0; i < 16; ++i) {
    if (i == 4 || i == 6 || i == 8 || i == 10) out[n++] = '-';
    out[n++] = hex[uuid[i] >> 4];
    out[n++] = hex[uuid[i] & 15];
  }
  out[n] = 0;
}

// "0x" and 16 hexadecimal digits (18 characters and a NUL).
inline void format_hex64(uint64_t v, char out[19]) {
  out[0] = '0';
  out[1] = 'x';
  for (int i = 0; i < 16; ++i) out[2 + i] = "0123456789abcdef"[(v >> (60 - 4 * i)) & 15];
  out[18] = 0;
}

// Appends v in decimal to out at n, with at least `digits` digits; returns the new length.
inline size_t append_decimal(char* out, size_t n, uint64_t v, int digits = 1) {
  char t[24];
  int k = 0;
  do {
    t[k++] = static_cast<char>('0' + v % 10);
    v /= 10;
  } while (v);
  while (k < digits) t[k++] = '0';
  while (k) out[n++] = t[--k];
  return n;
}

struct CivilTime {
  int year, month, day, hour, minute, second;
};

// Seconds since 1970 as a UTC date (the proleptic Gregorian calendar; days counted in eras of
// 400 years, which is the usual way to do without a table of months).
inline CivilTime civil_time(int64_t unix_seconds) {
  int64_t days = unix_seconds / 86400, rem = unix_seconds % 86400;
  if (rem < 0) rem += 86400, --days;
  days += 719468;  // to days since 0000-03-01
  const int64_t era = (days >= 0 ? days : days - 146096) / 146097;
  const int64_t doe = days - era * 146097;                                  // [0, 146096]
  const int64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;  // [0, 399]
  const int64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);              // [0, 365]
  const int64_t mp = (5 * doy + 2) / 153;                                   // [0, 11], March = 0
  CivilTime t;
  t.day = static_cast<int>(doy - (153 * mp + 2) / 5 + 1);
  t.month = static_cast<int>(mp < 10 ? mp + 3 : mp - 9);
  t.year = static_cast<int>(yoe + era * 400 + (t.month <= 2 ? 1 : 0));
  t.hour = static_cast<int>(rem / 3600);
  t.minute = static_cast<int>(rem % 3600 / 60);
  t.second = static_cast<int>(rem % 60);
  return t;
}

// "2026-12-19 03:04:05.00 +0000": the fraction is hundredths in a report's header
// (fraction_digits 2) and ten-thousandths in its body (4). out holds 40 bytes.
inline void format_timestamp(int64_t unix_seconds, uint32_t nanoseconds, int fraction_digits, char* out) {
  const CivilTime t = civil_time(unix_seconds);
  size_t n = append_decimal(out, 0, static_cast<uint64_t>(t.year), 4);
  out[n++] = '-';
  n = append_decimal(out, n, static_cast<uint64_t>(t.month), 2);
  out[n++] = '-';
  n = append_decimal(out, n, static_cast<uint64_t>(t.day), 2);
  out[n++] = ' ';
  n = append_decimal(out, n, static_cast<uint64_t>(t.hour), 2);
  out[n++] = ':';
  n = append_decimal(out, n, static_cast<uint64_t>(t.minute), 2);
  out[n++] = ':';
  n = append_decimal(out, n, static_cast<uint64_t>(t.second), 2);
  out[n++] = '.';
  uint64_t frac = nanoseconds % 1000000000u;
  for (int i = 9; i > fraction_digits; --i) frac /= 10;
  n = append_decimal(out, n, frac, fraction_digits);
  memcpy(out + n, " +0000", 7);
}

// "2026-12-19-030405", as a report's file name carries it. out holds 24 bytes.
inline void format_file_time(int64_t unix_seconds, char* out) {
  const CivilTime t = civil_time(unix_seconds);
  size_t n = append_decimal(out, 0, static_cast<uint64_t>(t.year), 4);
  out[n++] = '-';
  n = append_decimal(out, n, static_cast<uint64_t>(t.month), 2);
  out[n++] = '-';
  n = append_decimal(out, n, static_cast<uint64_t>(t.day), 2);
  out[n++] = '-';
  n = append_decimal(out, n, static_cast<uint64_t>(t.hour), 2);
  n = append_decimal(out, n, static_cast<uint64_t>(t.minute), 2);
  n = append_decimal(out, n, static_cast<uint64_t>(t.second), 2);
  out[n] = 0;
}

// ---- Signals --------------------------------------------------------------------------------

// Darwin signal numbers.
inline constexpr int kSigQuit = 3, kSigIll = 4, kSigTrap = 5, kSigAbrt = 6, kSigEmt = 7, kSigFpe = 8,
                     kSigBus = 10, kSigSegv = 11, kSigSys = 12;

// Whether the default action of a Darwin signal ends the process with a core image, which is
// when the system writes a crash report (signal(3): "create core image").
inline constexpr bool default_action_is_core(int dsig) {
  return dsig == kSigQuit || dsig == kSigIll || dsig == kSigTrap || dsig == kSigAbrt || dsig == kSigEmt ||
         dsig == kSigFpe || dsig == kSigBus || dsig == kSigSegv || dsig == kSigSys;
}

inline const char* signal_name(int dsig) {
  switch (dsig) {
    case kSigQuit: return "SIGQUIT";
    case kSigIll: return "SIGILL";
    case kSigTrap: return "SIGTRAP";
    case kSigAbrt: return "SIGABRT";
    case kSigEmt: return "SIGEMT";
    case kSigFpe: return "SIGFPE";
    case 9: return "SIGKILL";
    case kSigBus: return "SIGBUS";
    case kSigSegv: return "SIGSEGV";
    case kSigSys: return "SIGSYS";
    default: return "SIGNAL";
  }
}

// What a shell says of a process that such a signal ended, the report's termination indicator.
inline const char* signal_indicator(int dsig) {
  switch (dsig) {
    case kSigQuit: return "Quit: 3";
    case kSigIll: return "Illegal instruction: 4";
    case kSigTrap: return "Trace/BPT trap: 5";
    case kSigAbrt: return "Abort trap: 6";
    case kSigEmt: return "EMT trap: 7";
    case kSigFpe: return "Floating point exception: 8";
    case 9: return "Killed: 9";
    case kSigBus: return "Bus error: 10";
    case kSigSegv: return "Segmentation fault: 11";
    case kSigSys: return "Bad system call: 12";
    default: return "Signal";
  }
}

// The Mach exception a report names for the signal a process ended on: the faults are the
// exceptions XNU turns into those signals, anything else is EXC_CRASH.
inline const char* exception_type(int dsig, bool fault) {
  if (!fault) return "EXC_CRASH";
  switch (dsig) {
    case kSigSegv: case kSigBus: return "EXC_BAD_ACCESS";
    case kSigIll: return "EXC_BAD_INSTRUCTION";
    case kSigTrap: return "EXC_BREAKPOINT";
    case kSigFpe: return "EXC_ARITHMETIC";
    default: return "EXC_CRASH";
  }
}

// The name of an exit reason namespace (OS_REASON_*), null for one this does not know.
inline const char* reason_namespace_name(uint64_t ns) {
  static const char* const kNames[] = {
      nullptr,       "JETSAM",      "SIGNAL",        "CODESIGNING", "HANGTRACER", "TEST",
      "DYLD",        "LIBXPC",      "OBJC",          "EXEC",        "FRONTBOARD", "TCC",
      "REPORTCRASH", "COREANIMATION", "AGGREGATED",  "RUNNINGBOARD", "SKYWALK",   "SETTINGS",
      "LIBSYSTEM",   "FOUNDATION",  "WATCHDOG",      "METAL",       "WATCHKIT",   "GUARD",
  };
  return ns < sizeof kNames / sizeof kNames[0] ? kNames[ns] : nullptr;
}

// ---- Mach-O -----------------------------------------------------------------------------------

inline constexpr uint32_t kLcSegment64 = 0x19, kLcUuid = 0x1b;
inline constexpr uint32_t kSegmentCommandSize = 72, kSectionSize = 80;  // segment_command_64, section_64

// What a report says of an image, from its header and load commands as they are in memory.
struct ImageFacts {
  uint32_t filetype = 0;     // MH_EXECUTE 2, MH_DYLIB 6, MH_DYLINKER 7, MH_BUNDLE 8
  bool arm64e = false;       // the base CPU subtype is CPU_SUBTYPE_ARM64E
  bool has_uuid = false, has_text = false;
  uint8_t uuid[16] = {};
  uint64_t text_vmaddr = 0, text_vmsize = 0;  // __TEXT, as linked (before the slide)
  uint64_t crash_info = 0;   // the __crash_info section's address as linked, 0: none
};

// Reads the facts from a mach_header_64 (macho::kHeaderSize bytes) and as much of its command
// table as the caller has (cmds_len bytes: a table cut short gives what the commands before the
// cut say). False when the header is not an arm64 Mach-O image's.
inline bool image_facts(const uint8_t* header, const uint8_t* cmds, uint32_t cmds_len, ImageFacts* out) {
  const macho::Header h = macho::parse_header(header);
  if (h.magic != macho::kMagic64 || h.cputype != macho::kCpuTypeArm64) return false;
  *out = ImageFacts{};
  out->filetype = h.filetype;
  out->arm64e = (h.cpusubtype & 0x00ffffff) == 2;
  const uint32_t table = h.sizeofcmds < cmds_len ? h.sizeofcmds : cmds_len;
  uint32_t off = 0;
  for (uint32_t i = 0; i < h.ncmds && i < 4096; ++i) {
    uint32_t cmd = 0;
    const uint32_t size = macho::command_at(cmds, table, off, &cmd);
    if (!size) break;
    const uint8_t* c = cmds + off;
    if (cmd == kLcUuid && size >= 24) {
      memcpy(out->uuid, c + 8, 16);
      out->has_uuid = true;
    } else if (cmd == kLcSegment64 && size >= kSegmentCommandSize) {
      if (!out->has_text && strncmp(reinterpret_cast<const char*>(c + 8), "__TEXT", 16) == 0) {
        memcpy(&out->text_vmaddr, c + 24, 8);
        memcpy(&out->text_vmsize, c + 32, 8);
        out->has_text = true;
      }
      uint32_t nsects;
      memcpy(&nsects, c + 64, 4);
      for (uint32_t s = 0; s < nsects && kSegmentCommandSize + (s + 1) * uint64_t{kSectionSize} <= size; ++s) {
        const uint8_t* sect = c + kSegmentCommandSize + s * kSectionSize;
        if (strncmp(reinterpret_cast<const char*>(sect), "__crash_info", 16) == 0) memcpy(&out->crash_info, sect + 32, 8);
      }
    }
    off += size;
  }
  return true;
}

}  // namespace idroid::crashreport
