<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Crease

A tweak for an iPhone Duo in Carryseed: on the open Duo's Home Screen the icons obey the fold.
Close the Duo a little and the two halves of the screen become slopes: icons, widgets and the
Dock's apps slide down them into the crease, tilting and shrinking on the way, the far ones a
moment after the near ones. Open it flat and they spring back to their places. The outer
screen is left alone.

One Objective-C file and no hook: UIKit's own `UIHingeInteraction` (iOS 27.1) gives the
hinge's angle, the icons are found by walking SpringBoard's Home Screen and Dock windows, and
only their transforms are set, so SpringBoard's layout stays its own.

```sh
./build.sh                                  # needs Xcode
carryseed tweak install file=Crease.dylib   # answers "springboard": "loaded"
carryseed hinge to=flat                     # open the Duo, on its Home Screen
carryseed hinge angle=80                    # or drag the hinge slider in the window
carryseed log match=Crease lines=5          # the angle it saw, how far in the icons are
carryseed tweak remove name=Crease
```

The idea came from trying [Graviboard](https://github.com/benjweaver/graviboard), which turns
the Home Screen's icons into a physics playground driven by the phone's motion. A Duo has a
sensor no other iPhone has, so here the fold moves them. No code of Graviboard's is used.

Setting a device up for this: [Developing tweaks](../../../docs/tweak-development.md).
