---
title: "Carryseed 0.5: roothide packages, with tweaks only where you want them"
slug: roothide-on-carryseed
authors: [everett]
tags: [release, packages]
date: 2026-12-16T08:00:00Z
---

<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

Carryseed 0.5 adds a second kind of packages beside 0.4's rootless ones:
[roothide](https://github.com/roothide/Bootstrap). Its packages live in a hidden folder with a
random name instead of `/var/jb`, and tweaks go only into the apps you pick. Like 0.4, it is off
until you turn it on, and nothing of roothide's ships inside the app.

<!-- truncate -->

## Choose a kind

**Settings > Packages** now has a **Packages** menu: **Off**, **Rootless** or **roothide**. The
first start with roothide downloads roothide's Procursus bootstrap and Sileo from roothide's
project, checks them against fixed SHA-256s, and puts Sileo on the Home Screen, with roothide's
repository, Chariz and Havoc as its sources.

The two kinds cannot share one iOS: each has its own package database, and packages built for one
do not work in the other. Once one is installed the other is greyed out. To change, choose **Off**,
click **Remove Packages…**, and restart iOS: the packages, Sileo and the downloads are deleted, and
either kind can be turned on afresh.

## Tweaks in the apps you pick

With roothide, install **ElleKit** from the roothide repository in Sileo, then click **Choose
Apps…** in Settings and tick the apps tweaks may go into (**Home Screen** is SpringBoard). Carryseed
loads ElleKit only into those apps and their extensions; every other app runs as if no packages were
there. An app picks up a change when it next opens.

This is for stability: a tweak for one app cannot crash the others. It does not hide the packages
from apps that look for them, and Carryseed adds no feature for that.

## How it fits

roothide programs find their libraries through `.jbroot` links beside them. Packages installed
later do not bring those links, so Carryseed's kernel answers a missing `.jbroot` inside roothide's
folder as a link to it, as roothide's own runtime does. The rest is 0.4's: Carryseed's stand-ins for
`uicache`, `sbreload` and the like, registered as dpkg diversions, and Sileo asking iOS's installer
daemon to run apt as root.

The details are in [Packages and tweaks](/docs/packages/).
