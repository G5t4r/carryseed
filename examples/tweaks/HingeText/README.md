<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# HingeText

A tweak for an iPhone Duo in Carryseed: the Lock Screen's date line also shows the hinge's
angle, live, on both screens ("Fri Dec 18 · 95°"). One Objective-C file: a hook of
`-[UILabel setText:]` in SpringBoard with ElleKit to find the label, and UIKit's own
`UIHingeInteraction` (iOS 27.1) to read the hinge.

```sh
./build.sh                                     # needs Xcode
carryseed tweak install file=HingeText.dylib   # answers "springboard": "loaded"
carryseed hinge angle=95                       # or move the hinge slider in the window
carryseed log match=HingeText lines=5          # what it printed
carryseed tweak remove name=HingeText
```

Setting a device up for this: [Developing tweaks](../../../docs/tweak-development.md).
