// SPDX-License-Identifier: GPL-3.0-or-later

// Host test of the pieces of the crash report writer that touch nothing of a process
// (kernel/crashreport_format.h): the JSON writer's commas and escaping, the UUID and time
// forms, the signal tables, and the facts read from a synthetic Mach-O header (layouts from the
// public <mach-o/loader.h>).
//   scripts/test-host.sh
#include <cstdio>
#include <cstring>
#include <string>

#include "../../kernel/crashreport_format.h"

using namespace idroid;
using namespace idroid::crashreport;

static int failures;

static void expect(bool ok, const char* what) {
  if (!ok) {
    fprintf(stderr, "FAIL %s\n", what);
    ++failures;
  } else {
    printf("ok %s\n", what);
  }
}

static void expect_text(const std::string& got, const char* want, const char* what) {
  if (got != want) {
    fprintf(stderr, "FAIL %s:\n  got  %s\n  want %s\n", what, got.c_str(), want);
    ++failures;
  } else {
    printf("ok %s\n", what);
  }
}

static void put32(uint8_t* p, uint32_t v) { memcpy(p, &v, 4); }
static void put64(uint8_t* p, uint64_t v) { memcpy(p, &v, 8); }

static bool collect(void* ctx, const char* p, size_t n) {
  static_cast<std::string*>(ctx)->append(p, n);
  return true;
}

int main() {
  char buf[512];
  {
    Json j(buf, sizeof buf);
    j.begin_object();
    j.field("a", "x");
    j.field("n", uint64_t{18446744073709551615ull});
    j.key("neg");
    j.number_signed(-42);
    j.field_bool("t", true);
    j.key("list");
    j.begin_array();
    j.number(1);
    j.begin_object();
    j.end_object();
    j.string("s");
    j.begin_array();
    j.end_array();
    j.end_array();
    j.key("o");
    j.begin_object();
    j.field("k", uint64_t{0});
    j.end_object();
    j.end_object();
    expect(j.ok(), "writer ok");
    expect_text(std::string(buf, j.size()),
                "{\"a\":\"x\",\"n\":18446744073709551615,\"neg\":-42,\"t\":true,\"list\":[1,{},\"s\",[]],\"o\":{\"k\":0}}",
                "commas and nesting");
  }
  {
    Json j(buf, sizeof buf);
    const char raw[] = "q\"b\\n\nt\tr\r\x01\x1f\x7f/";
    j.string(raw);
    expect_text(std::string(buf, j.size()), "\"q\\\"b\\\\n\\nt\\tr\\r\\u0001\\u001f\\u007f/\"", "escapes");
  }
  {
    Json j(buf, sizeof buf);
    // Valid: U+00E9, U+4E2D, U+1F600. Invalid: a lone continuation, an overlong '/', a
    // surrogate, a sequence cut by the end.
    const char raw[] = "\xc3\xa9\xe4\xb8\xad\xf0\x9f\x98\x80|\x80|\xc0\xaf|\xed\xa0\x80|\xe4\xb8";
    j.string(raw);
    expect_text(std::string(buf, j.size()),
                "\"\xc3\xa9\xe4\xb8\xad\xf0\x9f\x98\x80|\\ufffd|\\ufffd\\ufffd|\\ufffd\\ufffd\\ufffd|\\ufffd\\ufffd\"",
                "UTF-8 kept, other bytes replaced");
  }
  {
    Json j(buf, sizeof buf);
    j.string("a\0b", 3);
    expect_text(std::string(buf, j.size()), "\"a\\u0000b\"", "embedded NUL");
  }
  {
    char small[8];
    Json j(small, sizeof small);
    j.string("longer than the buffer");
    expect(!j.ok() && j.size() <= sizeof small, "overflow without a flush is noted, not written");
  }
  {
    char small[7];
    std::string all;
    Json j(small, sizeof small, collect, &all);
    j.begin_object();
    j.field("key", "a value longer than the buffer");
    j.key("x");
    j.begin_array();
    for (uint64_t i = 0; i < 20; ++i) j.number(i);
    j.end_array();
    j.end_object();
    j.newline();
    expect(j.finish(), "flushed writer ok");
    expect_text(all,
                "{\"key\":\"a value longer than the buffer\",\"x\":[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19]}\n",
                "flushing in pieces loses nothing");
  }

  {
    const uint8_t uuid[16] = {0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10};
    char out[37];
    format_uuid(uuid, out);
    expect_text(out, "01234567-89ab-cdef-fedc-ba9876543210", "uuid");
    format_uuid(uuid, out, true);
    expect_text(out, "01234567-89AB-CDEF-FEDC-BA9876543210", "uuid, upper case");
    char hex[19];
    format_hex64(0x10, hex);
    expect_text(hex, "0x0000000000000010", "hex64");
  }
  {
    char out[40];
    format_timestamp(1797649445, 67890000, 2, out);  // 2026-12-19 03:04:05 UTC
    expect_text(out, "2026-12-19 03:04:05.06 +0000", "header timestamp");
    format_timestamp(1797649445, 67890000, 4, out);
    expect_text(out, "2026-12-19 03:04:05.0678 +0000", "body timestamp");
    format_file_time(1797649445, out);
    expect_text(out, "2026-12-19-030405", "file name time");
    format_timestamp(0, 0, 2, out);
    expect_text(out, "1970-01-01 00:00:00.00 +0000", "epoch");
    format_timestamp(951782399, 999999999, 4, out);  // the last second of 2000-02-28
    expect_text(out, "2000-02-28 23:59:59.9999 +0000", "before a leap day");
    format_timestamp(951782400, 0, 2, out);
    expect_text(out, "2000-02-29 00:00:00.00 +0000", "leap day of a century divisible by 400");
    format_timestamp(4107542400, 0, 2, out);
    expect_text(out, "2100-03-01 00:00:00.00 +0000", "no leap day in 2100");
  }
  {
    expect(default_action_is_core(6) && default_action_is_core(11) && default_action_is_core(3), "core signals");
    expect(!default_action_is_core(9) && !default_action_is_core(15) && !default_action_is_core(13), "others are not");
    expect_text(exception_type(11, true), "EXC_BAD_ACCESS", "SIGSEGV");
    expect_text(exception_type(10, true), "EXC_BAD_ACCESS", "SIGBUS");
    expect_text(exception_type(4, true), "EXC_BAD_INSTRUCTION", "SIGILL");
    expect_text(exception_type(5, true), "EXC_BREAKPOINT", "SIGTRAP");
    expect_text(exception_type(8, true), "EXC_ARITHMETIC", "SIGFPE");
    expect_text(exception_type(6, false), "EXC_CRASH", "SIGABRT");
    expect_text(exception_type(5, false), "EXC_CRASH", "a SIGTRAP sent, not taken");
    expect_text(signal_name(6), "SIGABRT", "signal name");
    expect_text(signal_indicator(6), "Abort trap: 6", "abort indicator");
    expect_text(signal_indicator(11), "Segmentation fault: 11", "segv indicator");
    expect_text(reason_namespace_name(6), "DYLD", "reason namespace");
    expect(reason_namespace_name(0) == nullptr && reason_namespace_name(1000) == nullptr, "unknown namespaces");
  }

  // A synthetic arm64e dylib: __PAGEZERO-less, with __TEXT, a __DATA segment that holds
  // __crash_info, and LC_UUID.
  {
    uint8_t header[macho::kHeaderSize] = {};
    uint8_t cmds[512] = {};
    uint32_t off = 0, ncmds = 0;
    auto segment = [&](const char* name, uint64_t vmaddr, uint64_t vmsize, const char* sect, uint64_t sect_addr) {
      uint8_t* c = cmds + off;
      const uint32_t size = kSegmentCommandSize + (sect ? kSectionSize : 0);
      put32(c, kLcSegment64);
      put32(c + 4, size);
      strncpy(reinterpret_cast<char*>(c + 8), name, 16);
      put64(c + 24, vmaddr);
      put64(c + 32, vmsize);
      put32(c + 64, sect ? 1 : 0);
      if (sect) {
        strncpy(reinterpret_cast<char*>(c + 72), sect, 16);
        strncpy(reinterpret_cast<char*>(c + 72 + 16), name, 16);
        put64(c + 72 + 32, sect_addr);
        put64(c + 72 + 40, 64);
      }
      off += size;
      ++ncmds;
    };
    segment("__TEXT", 0x180000000ull, 0x24000, "__text", 0x180001000ull);
    segment("__DATA", 0x1d0000000ull, 0x8000, "__crash_info", 0x1d0000040ull);
    const uint8_t uuid[16] = {0xde, 0xad, 0xbe, 0xef, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12};
    put32(cmds + off, kLcUuid);
    put32(cmds + off + 4, 24);
    memcpy(cmds + off + 8, uuid, 16);
    off += 24;
    ++ncmds;
    put32(header, macho::kMagic64);
    put32(header + 4, macho::kCpuTypeArm64);
    put32(header + 8, 0x80000002);  // CPU_SUBTYPE_ARM64E with the ptrauth ABI bit
    put32(header + 12, 6);          // MH_DYLIB
    put32(header + 16, ncmds);
    put32(header + 20, off);

    ImageFacts f;
    expect(image_facts(header, cmds, off, &f), "image parsed");
    expect(f.filetype == 6 && f.arm64e, "file type and arm64e");
    expect(f.has_text && f.text_vmaddr == 0x180000000ull && f.text_vmsize == 0x24000, "__TEXT address and size");
    expect(f.has_uuid && !memcmp(f.uuid, uuid, 16), "LC_UUID");
    expect(f.crash_info == 0x1d0000040ull, "__crash_info section");
    char text[37];
    format_uuid(f.uuid, text);
    expect_text(text, "deadbeef-0102-0304-0506-0708090a0b0c", "its uuid as text");

    // The table cut after the first segment: what came before the cut is still read.
    ImageFacts cut;
    expect(image_facts(header, cmds, kSegmentCommandSize + kSectionSize + 10, &cut), "cut table parsed");
    expect(cut.has_text && !cut.has_uuid && cut.crash_info == 0, "only the commands before the cut");

    // A command that claims to run past the table ends the walk.
    uint8_t bad[sizeof cmds];
    memcpy(bad, cmds, sizeof bad);
    put32(bad + 4, 0x10000);
    ImageFacts none;
    expect(image_facts(header, bad, off, &none) && !none.has_text && !none.has_uuid, "an overlong command is not read");
    // A section count larger than the command holds reads only the sections that are there.
    memcpy(bad, cmds, sizeof bad);
    put32(bad + 64, 1000);
    expect(image_facts(header, bad, off, &none) && none.has_text && none.has_uuid, "a false section count");

    put32(header + 8, 0);  // CPU_SUBTYPE_ARM64_ALL
    expect(image_facts(header, cmds, off, &f) && !f.arm64e, "arm64");
    put32(header + 4, 0x01000007);  // CPU_TYPE_X86_64
    expect(!image_facts(header, cmds, off, &f), "another processor's image is refused");
    put32(header, 0xfeedface);
    expect(!image_facts(header, cmds, off, &f), "a 32-bit magic is refused");
  }

  if (failures) {
    fprintf(stderr, "%d failure(s)\n", failures);
    return 1;
  }
  printf("crashreporttest: all ok\n");
  return 0;
}
