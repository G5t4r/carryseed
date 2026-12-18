// SPDX-License-Identifier: GPL-3.0-or-later
// Crease: a tweak for iPhone Duo. On the inner screen's Home Screen, the icons obey the fold:
// as the Duo closes, the two halves of the screen become slopes and the icons slide down them
// into the crease, tilting and shrinking as they go; open it flat and they spring back to
// their places. Move the hinge slider in Carryseed's window, or `carryseed hinge angle=70`.
//
// It has no hook at all. The hinge is read with UIKit's own UIHingeInteraction (iOS 27.1),
// and the icons are found by walking SpringBoard's Home Screen and Dock windows (their class
// names, read with a probe tweak and `carryseed log`: SBHomeScreenWindow, SBFloatingDockWindow,
// SBIconView). Only transforms are set, so SpringBoard's own layout is left alone.
//   ./build.sh && carryseed tweak install file=Crease.dylib
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static const char kWatched;
static CGFloat fold;  // 0: flat, icons at rest; 1: closed as far as the inner screen stays on
static NSTimer *settle;
static NSHashTable<UIView *> *unclipped;  // views whose clipping is off while the icons are out of place

static void collect(UIView *view, Class icon, NSMutableArray<UIView *> *into) {
  if ([view isKindOfClass:icon]) {
    [into addObject:view];
    return;
  }
  for (UIView *sub in view.subviews) collect(sub, icon, into);
}

// The inner screen is the one that is wider than tall; its crease runs down the middle.
static BOOL hasCrease(UIWindow *window) { return window.bounds.size.width > window.bounds.size.height; }

static void arrange(UIWindowScene *scene, BOOL animated) {
  Class icon = NSClassFromString(@"SBIconView");
  if (!icon) return;
  for (UIWindow *window in scene.windows) {
    NSString *kind = NSStringFromClass(window.class);
    if (window.hidden || !hasCrease(window)) continue;
    if (![kind isEqualToString:@"SBHomeScreenWindow"] && ![kind isEqualToString:@"SBFloatingDockWindow"]) continue;
    NSMutableArray<UIView *> *icons = [NSMutableArray array];
    collect(window, icon, icons);
    CGFloat width = window.bounds.size.width, crease = width / 2;
    for (UIView *view in icons) {
      // Where the icon rests (its center ignores the transform set here).
      CGPoint rest = [view.superview convertPoint:view.center toView:window];
      if (rest.x < 0 || rest.x > width) {  // on a page that is not showing: left where it is
        view.transform = CGAffineTransformIdentity;
        continue;
      }
      // The Home Screen's two halves each clip what they hold; an icon on its way to the
      // crease leaves its half, so the clipping is off until the icons are back.
      for (UIView *up = view.superview; fold > 0 && up && up != window; up = up.superview) {
        if (!up.clipsToBounds) continue;
        up.clipsToBounds = NO;
        [unclipped addObject:up];
      }
      CGFloat away = rest.x - crease, reach = MIN(fabs(away) / crease, 1);
      // Down the slope: all the way for the icons by the crease, most of it for the far ones,
      // with a tilt the way it slides and a little shrinking, as if seen down the slope.
      CGFloat slide = -away * fold * (0.92 - 0.25 * reach);
      CGFloat wobble = 0.6 + 0.4 * sin(rest.y * 0.07 + rest.x * 0.03);
      CGAffineTransform t = CGAffineTransformMakeTranslation(slide, 18 * fold * reach * wobble);
      t = CGAffineTransformRotate(t, (away > 0 ? -1 : 1) * 0.42 * fold * wobble);
      t = CGAffineTransformScale(t, 1 - 0.22 * fold, 1 - 0.22 * fold);
      if (!animated) {
        view.transform = t;
        continue;
      }
      // The far icons start a moment later, so the row pours instead of marching.
      [UIView animateWithDuration:0.55 delay:0.10 * reach usingSpringWithDamping:0.62 initialSpringVelocity:0.4
                          options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                       animations:^{ view.transform = t; } completion:nil];
    }
  }
}

static void arrangeAll(BOOL animated) {
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
    if ([scene isKindOfClass:UIWindowScene.class]) arrange((UIWindowScene *)scene, animated);
  if (fold == 0 && unclipped.count) {
    // Flat again: once the icons have sprung back, the halves clip as they did.
    NSArray<UIView *> *views = unclipped.allObjects;
    [unclipped removeAllObjects];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if (fold == 0) for (UIView *view in views) view.clipsToBounds = YES;
      else for (UIView *view in views) [unclipped addObject:view];
    });
  }
}

static void watch(void) {
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
      if (![NSStringFromClass(window.class) isEqualToString:@"SBHomeScreenWindow"]) continue;
      if (objc_getAssociatedObject(window, &kWatched)) continue;
      objc_setAssociatedObject(window, &kWatched, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      [window addInteraction:[[UIHingeInteraction alloc] initWithUpdateHandler:^(UIHingeInteraction *interaction, UIHingeInteractionUpdate *update) {
        UIHinge *hinge = update.hinge;
        if (!hinge) return;
        CGFloat degrees = hinge.angle * 180 / M_PI;  // the angle is in radians
        // Flat down to 165 degrees: at rest. From there to 40: all the way into the crease.
        CGFloat now = MIN(MAX((165 - degrees) / 125, 0), 1);
        if (fabs(now - fold) < 0.004) return;
        if (floor(now * 10) != floor(fold * 10)) NSLog(@"Crease: hinge %.0f°, icons %.0f%% of the way in", degrees, now * 100);
        fold = now;
        arrangeAll(YES);
      }]];
      NSLog(@"Crease: watching the hinge from a %.0f x %.0f Home Screen", window.bounds.size.width, window.bounds.size.height);
    }
  }
}

__attribute__((constructor)) static void start(void) {
  if (@available(iOS 27.1, *)) {
    // Nothing of UIKit here: SpringBoard has not started yet. Once it has, look for its
    // windows, and again now and then (the inner screen's appear when the Duo first opens;
    // a page scrolled while folded brings icons that were not arranged).
    unclipped = [NSHashTable weakObjectsHashTable];
    dispatch_async(dispatch_get_main_queue(), ^{
      settle = [NSTimer scheduledTimerWithTimeInterval:0.7 repeats:YES block:^(NSTimer *timer) {
        watch();
        if (fold > 0) arrangeAll(YES);
      }];
    });
    NSLog(@"Crease: loaded");
  }
}
