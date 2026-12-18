<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# LockText

A first tweak for a device in Carryseed: the Lock Screen's "Swipe up to open" reads "Hello from
Carryseed". One Objective-C file that hooks `-[UILabel setText:]` in SpringBoard with ElleKit.

```sh
./build.sh                                    # needs Xcode
carryseed tweak install file=LockText.dylib   # answers "springboard": "loaded"
carryseed log match=LockText                  # what it printed
carryseed tweak remove name=LockText
```

Setting a device up for this: [Developing tweaks](../../../docs/tweak-development.md).
