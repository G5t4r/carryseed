---
title: "Carryseed 0.9: a place to develop tweaks, starting on an iPhone Duo"
slug: a-place-to-develop-tweaks
authors: [everett]
tags: [release, tweaks, agents]
date: 2026-12-18T21:00:00Z
---

<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

Writing a tweak has always started with hardware: a phone on a firmware that can be
jailbroken, a cable, and the knowledge that a bad hook in SpringBoard may cost you an evening.
Carryseed 0.9 is the first step of something else: a tweak development platform that is a
window on your Mac. You build a tweak, one command puts it into iOS, and seven seconds later
the same command tells you whether SpringBoard came up with it. If the tweak crashes
SpringBoard, it is taken out again before you have switched windows.

It starts on the iPhone Duo, because a folding iPhone is where a tweak developer has the most
to try and the least hardware to try it on.

<!-- truncate -->

[![Developing a tweak on a device: write the hook, build it, carryseed tweak install, SpringBoard restarts, look at the screen and the log](/diagrams/tweak-loop.svg)](pathname:///diagrams/tweak-loop.svg)

## Where this is going

The goal is a modern platform for developing tweaks, and three things are meant by modern.

**Simple.** No device to find, no jailbreak to keep alive, no SSH. A device in Carryseed is
the unmodified firmware Apple ships, running on your Mac's own CPU and GPU, with Sileo,
Procursus and ElleKit one switch away. A new device takes a few minutes to set up and can be
thrown away and made again.

**Easy to debug.** A crash should cost seconds and tell you why. What the system prints
should be one command away. In the stages after this one: crash reports with symbols, the
system's own code to read and search, and a debugger.

**Made for the AI era.** Everything is a command with a JSON answer, and every command is
also an MCP tool. An agent such as Claude Code can write a hook, install it, look at the
screen, read the log and try again, and a wrong guess costs it ten seconds and nothing else.
That loop, not a chat window, is what makes an AI useful for this kind of work.

## The loop, by hand

Turn on **Develop on this device** in a device's Settings > General, turn on Packages with
Tweaks, restart it, and ready it once:

```sh
carryseed tweak setup
```

Then take the first example from the repository. It is one Objective-C file that changes the
Lock Screen's "Swipe up to open", and it builds with Xcode's iOS SDK alone, no Theos needed:

```sh
cd examples/tweaks/LockText
./build.sh
carryseed tweak install file=LockText.dylib
```

```json
{
  "installed" : "LockText",
  "reloaded" : { "com.apple.springboard" : "restarted" },
  "springboard" : "loaded"
}
```

The command signs the dylib if it is not signed, copies it with its filter into ElleKit's
folder, restarts SpringBoard, waits for it, and checks that the tweak is really mapped in the
new process. A Theos package goes the same way:

```sh
make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1
carryseed tweak install file=packages/com.example.mytweak_0.0.1_iphoneos-arm64.deb
```

## When it goes wrong

A tweak that raises an exception one second after SpringBoard starts would, on a phone, put
you in safe mode and send you looking for a crash log. Here is the same tweak in Carryseed:

```sh
carryseed tweak install file=Crash.dylib
```

```json
{
  "springboard" : "crashed",
  "removed" : "Crash",
  "recovered" : true,
  "log" : [
    "… SpringBoard[245:4556] Crash: about to raise",
    "… *** Terminating app due to uncaught exception 'CrashTweak', reason: 'this tweak is broken on purpose'"
  ]
}
```

Eighteen seconds, start to finish: SpringBoard crashed twice, the tweak was removed, safe
mode was ended, SpringBoard came back with your other tweaks, and the reason is in the answer.

And for everything that does not crash but does not work either, there is the log. On a
device you develop on, Carryseed keeps what SpringBoard and every app print, `NSLog` and
`os_log` included:

```sh
carryseed log match=LockText
carryseed log bundle=com.apple.Preferences lines=50
carryseed log previous=true        # the run before this one
```

## On an iPhone Duo

The second example exists only because of the Duo. `HingeText` adds the hinge's angle to the
Lock Screen's date line, live, on both screens:

```sh
carryseed tweak install file=examples/tweaks/HingeText/HingeText.dylib
carryseed hinge angle=95
```

The date line now reads "Fri Dec 18 · 95°", and it follows the hinge slider in the device's
window, from 0° on the outer screen to 180° on the inner one. The tweak is sixty lines: one
hook to find the label, and UIKit's own `UIHingeInteraction` to read the hinge. Finding that
label took two throwaway tweaks that logged what they saw, each a ten-second round. That is
the kind of exploring this platform is for.

## The loop, by an agent

Give your agent the skill once:

```sh
carryseed skill install
```

and ask for what you want:

> On my iPhone Duo in Carryseed, write a tweak that shows the battery percentage in the Lock
> Screen's date line.

It writes the file, builds it, installs it, reads `springboard` in the answer, looks at the
screen, and reads the log when the hook does not take. You watch every step on the device's
window, can stop it there, and it reaches only the device you marked for development: not
your Mac, and not your other devices.

## What is in 0.9.0, and what comes next

In this release: the `tweak`, `log`, `exec`, `push`, `pull` and `kill` commands and their MCP
tools, packages on the iPhone Duo, the per-device Develop switch, two examples, and a chapter
in the skill. [Developing tweaks](/docs/tweak-development) is the guide.

Next, in this order:

1. **Crashes with symbols**: a crash report on the Mac that names the function, and safe mode
   for a single app.
2. **Reading the system**: class dumps, disassembly and symbol search over the device's own
   shared cache, and Frida for looking at a running process.
3. **A debugger**: `lldb` attached to a process in the device, breakpoints included.

What it is not: a way around app protections. Carryseed runs unencrypted apps and the system
itself; it does not decrypt App Store apps and has no features for hiding from them.

It is early, and a tweak that works here still has to be tried on a real phone before you
ship it: pointer authentication is not enforced here, for one. But the slow part of tweak
development has never been the last test. It is the hundred small rounds before it, and those
now take seconds, on a phone that folds.

```sh
brew install --cask everettjf/tap/carryseed
```
