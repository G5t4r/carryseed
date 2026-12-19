---
title: "Carryseed 0.10: developer tools on the device itself"
slug: tools-on-the-device
authors: [everett]
tags: [release, tweaks, tools]
date: 2026-12-19T23:00:00Z
---

<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

0.9 made the Mac the place to develop tweaks: build there, install with one command, read the
log and the crash report there. 0.10 moves the other half into iOS. A device in Carryseed now
runs the tools a tweak developer would put on a phone: an IDE, a terminal, a process viewer, a
file manager and an SSH server. They are ordinary iOS programs on the unmodified firmware, and
most of the work in this release was making the kernel answer them the way XNU does.

<!-- truncate -->

## What you get

- **Irisin** is the package manager for new devices (0.10.0). Devices set up before keep
  Sileo, and Sileo can still be installed beside Irisin.
- **Apelin**, an open-source IDE, writes, builds and packages a tweak inside iOS (0.10.1).
- **iGhostVT** (terminal), **Inspector** (processes) and **Fila** (files) install from the
  OwnGoal source in Irisin and work, their extensions too (0.10.3 to 0.10.5). Terminals have
  their Darwin names, so `tty` works (0.10.6).
- **`carryseed forward`** joins a port of the Mac to one in the device (0.10.2), and **ssh**
  reaches the OpenSSH package's server on port 22 (0.10.10). Commands over ssh end as they should
  (0.10.13), and `sudo` works for the `mobile` user, because set-user-ID programs run as their
  owner (0.10.11).
- Inspector shows every process (0.10.4), its loaded modules (0.10.12), and its threads and open
  files (0.10.14).

The [device tools page](/docs/device-tools) lists each tool, its source and license, and how
to install it.

## Why there were fifteen releases

Every tool touched a corner of the kernel that the system apps never had: thread names,
another process's open sockets, the regions of its memory, its exception handlers. Carryseed's
kernel answers a call it does not know yet with an empty answer and a line in the log, so each
new tool found new gaps. After a few rounds of finding them one at a time, 0.10.14 went looking:
we installed six tools and opened 22 common apps with the log of missing calls on, counted what
was missing, and filled the gaps in order, most-called first.

Each fix comes with an [ABI test](/docs/abi-tests): a small program built twice from one
source, run once on this Mac's own XNU and once in a device, whose two records must agree. 0.10
added fifteen of them. Where Carryseed cannot do what XNU does, the difference is listed with
its reason rather than hidden.

The last release, 0.10.15, closed two crashes the sweep had left:

- **SpringBoard, once, on a Duo.** iOS pages are 16 KiB, and the Linux under Carryseed uses
  4 KiB pages. Read a mapped file a little past its end, and a phone gives zeros up to the end
  of that 16 KiB page. Here the last few 4 KiB pages raised SIGBUS instead, and an image decoder
  reading just past the end of an ASTC image took SpringBoard down. Those pages now read as zeros.
- **locationd, at every stop.** It turned out to crash only while iOS shut down: launchd stops
  systemstatusd first, and locationd's status publisher keeps re-sending to it until its stack
  runs out. A phone's crash reporter has stopped by then, so no report is written there.
  Carryseed now keeps the `kern.willshutdown` flag that launchd sets, and writes no crash
  reports after it.

## What is next

0.11 is about the AI agent you already use, not a new one inside Carryseed. Claude Code, Codex
and others can already work a device through the `carryseed` command and its MCP server. Next
they should see the screen more accurately, leave a record of every step, and hear you: hold a
key, speak, and the Mac's own speech recognition hands your words to your agent.

**Update (0.10.16).** 0.10 ends one release later than this post first said. In 0.10.16 a
program's own handler for a crash signal is called, as on a phone: a fault no Mach exception
handler takes becomes SIGSEGV, SIGBUS, SIGILL or SIGTRAP, chosen by the same rules this Mac's XNU
follows. Crash-reporting SDKs and some runtimes depend on this. The last calls the sweep had
found are answered too, each checked against XNU.

Carryseed 0.10.16 is on the [releases page](https://github.com/everettjf/carryseed/releases/latest),
or `brew upgrade --cask everettjf/tap/carryseed`.
