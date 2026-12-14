# Carryseed documentation

Developer and technical documentation for Carryseed, a fork of [iDroid](https://github.com/tiann/iDroid).
To set up and use Carryseed on a Mac, read the [user guide](user-guide.md). The documents below
come from iDroid and describe the Android design Carryseed inherits.

## Documents

- [Architecture & layout](architecture.md) — how `ikernel`, the Android app, firmware
  preparation (`fwprep`), and the panel/audio links work, plus the full repository layout.
- [Building & staging](building.md) — build toolchains, building every component, deploying
  from a computer (`scripts/demo.sh`), and host-side `work/` firmware paths.
- [Development & debugging](development.md) — `IDROID_TARGET` (`shell`, `app` or
  `local`), running tests, `ikernel` CLI options, `tools/panel.py`, `fwprep data`/`cache`
  workflows, and common debugging pitfalls.
- [GPU engineering notes](gpu/README.md) — deep-dive investigations and Vulkan driver
  workarounds (for GPU architecture, build, tests, and benchmarks, see
  [gpu/README.md](../gpu/README.md)).

## Top-level project files

- [README.md](../README.md) — user-facing overview, demo, requirements, and quick start.
- [AGENTS.md](../AGENTS.md) — concise entry point and progressive-disclosure guide for
  coding agents.
- [KNOWN-ISSUES.md](../KNOWN-ISSUES.md) — known user-facing issues, device requirements, and
  GPU support status.
- [CONTRIBUTING.md](../CONTRIBUTING.md) — license headers, DCO sign-off, and clean-room
  rules.
- [TRADEMARKS.md](../TRADEMARKS.md) — iDroid's rules for its name and logo, which is why this fork has its own name.
