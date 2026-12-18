// SPDX-License-Identifier: GPL-3.0-or-later
// LockText: a first tweak for Carryseed. In SpringBoard, the Lock Screen's "Swipe up to open"
// reads what you choose instead. It hooks -[UILabel setText:] with ElleKit's MSHookMessageEx,
// found at run time so that this file builds with nothing but the iOS SDK:
//   ./build.sh && carryseed tweak install file=LockText.dylib
#import <UIKit/UIKit.h>
#import <dlfcn.h>

static NSString *const kReplacement = @"Hello from Carryseed";

static void (*originalSetText)(UILabel *, SEL, NSString *);

static void replacedSetText(UILabel *self, SEL _cmd, NSString *text) {
  if ([text isKindOfClass:NSString.class] && [text hasPrefix:@"Swipe up"]) text = kReplacement;
  originalSetText(self, _cmd, text);
}

__attribute__((constructor)) static void start(void) {
  // ElleKit, under the packages' root: rootless here; a roothide build would ask jbroot().
  void *ellekit = dlopen("/var/jb/usr/lib/libellekit.dylib", RTLD_NOW);
  void (*hook)(Class, SEL, IMP, IMP *) = ellekit ? dlsym(ellekit, "MSHookMessageEx") : NULL;
  if (!hook) {
    NSLog(@"LockText: ElleKit is not here (%s)", dlerror());
    return;
  }
  hook(UILabel.class, @selector(setText:), (IMP)replacedSetText, (IMP *)&originalSetText);
  NSLog(@"LockText: loaded");
}
