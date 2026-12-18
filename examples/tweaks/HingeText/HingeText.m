// SPDX-License-Identifier: GPL-3.0-or-later
// HingeText: a tweak for iPhone Duo. The Lock Screen's date line also shows the hinge's
// angle, live, on both of the Duo's screens ("Fri Dec 18 · 95°"): move the hinge slider in
// Carryseed's window and watch it follow. It hooks -[UILabel setText:] in SpringBoard with
// ElleKit's MSHookMessageEx to find that label, and reads the hinge with UIKit's own
// UIHingeInteraction (iOS 27.1), so it needs nothing but the iOS SDK:
//   ./build.sh && carryseed tweak install file=HingeText.dylib
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

static void (*originalSetText)(UILabel *, SEL, NSString *);
static NSString *angle = @"";  // "95°", once the hinge has told
static const char kDate;       // on a watched label: the date SpringBoard last gave it

// The date line is a label inside a CSProminentSubtitleDateView (found by logging the
// superviews of every label whose text held today's date: `carryseed log match=...`).
static BOOL isDateLine(UILabel *label) {
  return [NSStringFromClass(label.superview.class) isEqualToString:@"CSProminentSubtitleDateView"];
}

static NSString *line(NSString *date) {
  return angle.length ? [NSString stringWithFormat:@"%@  ·  %@", date, angle] : date;
}

static void replacedSetText(UILabel *self, SEL _cmd, NSString *text) {
  if (![text isKindOfClass:NSString.class] || !isDateLine(self)) {
    originalSetText(self, _cmd, text);
    return;
  }
  if (!objc_getAssociatedObject(self, &kDate)) {
    // The first time this label is seen (there is one on each screen), it starts to follow
    // the hinge. Afterwards SpringBoard's own date gets the latest reading added.
    __weak UILabel *label = self;
    [self addInteraction:[[UIHingeInteraction alloc] initWithUpdateHandler:^(UIHingeInteraction *interaction, UIHingeInteractionUpdate *update) {
      UIHinge *hinge = update.hinge;
      NSString *now = hinge ? [NSString stringWithFormat:@"%.0f°", hinge.angle * 180 / M_PI] : @"";  // the angle is in radians
      if (![now isEqualToString:angle]) NSLog(@"HingeText: %@ (status %ld)", now, (long)hinge.status);
      angle = now;
      NSString *date = objc_getAssociatedObject(label, &kDate);
      if (label && date) originalSetText(label, @selector(setText:), line(date));
    }]];
  }
  objc_setAssociatedObject(self, &kDate, text, OBJC_ASSOCIATION_COPY_NONATOMIC);
  originalSetText(self, _cmd, line(text));
}

__attribute__((constructor)) static void start(void) {
  // ElleKit, under the packages' root: rootless here; a roothide build would ask jbroot().
  void *ellekit = dlopen("/var/jb/usr/lib/libellekit.dylib", RTLD_NOW);
  void (*hook)(Class, SEL, IMP, IMP *) = ellekit ? dlsym(ellekit, "MSHookMessageEx") : NULL;
  if (!hook) {
    NSLog(@"HingeText: ElleKit is not here (%s)", dlerror());
    return;
  }
  hook(UILabel.class, @selector(setText:), (IMP)replacedSetText, (IMP *)&originalSetText);
  NSLog(@"HingeText: loaded");
}
