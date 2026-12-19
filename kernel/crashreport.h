// SPDX-License-Identifier: GPL-3.0-or-later

// Crash reports (.ips files) for guest processes that end abnormally, written by ikernel itself
// into /private/var/mobile/Library/Logs/CrashReporter. See crashreport.cpp.
#pragma once
#include <cstdint>
#include <signal.h>
#include <ucontext.h>

namespace idroid::crashreport {

// A fatal fault of guest code: the Linux signal, its siginfo and the registers it was taken
// with. Called from the signal handler, before the process ends on the signal.
void write_fault(int lsig, const siginfo_t* si, const ucontext_t* uc);

// The process ends on a Darwin signal's default action with no fault behind it (abort()'s
// SIGABRT). uc: the guest registers of the calling thread where it has them (the system call
// that sent the signal), or null.
void write_signal(int dsig, const ucontext_t* uc);

// The process ends itself with a reason (abort_with_payload, terminate_with_payload on itself):
// the reason's namespace, code and flags, and the guest address of its string (0: none).
void write_reason(uint64_t reason_namespace, uint64_t code, uint64_t flags, uint64_t text_addr,
                  const ucontext_t* uc);

// A thread sent its own process (or itself) the Darwin signal dsig from a system call whose
// guest registers are uc. Where the signal's default action ends a process with a core image,
// the guest left it at that action and `blocked` (the thread's Darwin signal mask) lets it
// through, this writes the report and ends the process on the signal: it does not return.
// Otherwise it does nothing.
void signal_to_self(int dsig, uint32_t blocked, const ucontext_t* uc);

}  // namespace idroid::crashreport
