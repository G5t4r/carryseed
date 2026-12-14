// SPDX-License-Identifier: GPL-3.0-or-later
// A small app to try installing: a label and a button that counts taps. It uses the UIScene
// life cycle, which apps built with the iOS 27 SDK must adopt (UIKit refuses to launch them
// otherwise); Info.plist names HelloScene in UIApplicationSceneManifest.
#import <UIKit/UIKit.h>

@interface HelloDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation HelloDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
  return YES;
}
@end

@interface HelloScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic) NSInteger taps;
@end

@implementation HelloScene
- (void)tap:(UIButton *)button {
  self.taps++;
  [button setTitle:[NSString stringWithFormat:@"Taps: %ld", (long)self.taps] forState:UIControlStateNormal];
}

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)options {
  if (![scene isKindOfClass:UIWindowScene.class]) return;
  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
  UIViewController *vc = [UIViewController new];
  vc.view.backgroundColor = UIColor.systemBackgroundColor;
  UILabel *label = [UILabel new];
  label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
  label.text = @"Hello from Carryseed";
  UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
  [button setTitle:@"Tap me" forState:UIControlStateNormal];
  [button addTarget:self action:@selector(tap:) forControlEvents:UIControlEventTouchUpInside];
  UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label, button]];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.alignment = UIStackViewAlignmentCenter;
  stack.spacing = 16;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [vc.view addSubview:stack];
  [stack.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor].active = YES;
  [stack.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor].active = YES;
  self.window.rootViewController = vc;
  [self.window makeKeyAndVisible];
}
@end

int main(int argc, char **argv) {
  @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(HelloDelegate.class)); }
}
