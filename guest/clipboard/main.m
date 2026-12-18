// SPDX-License-Identifier: GPL-3.0-or-later
// The host sends clipboard data over a private Unix socket, never through a file.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
static UILabel *label;
static NSString *socketError;
static void reportSocketError(NSString *error) {
  NSLog(@"Clipboard socket: %@", error);
  dispatch_async(dispatch_get_main_queue(), ^{
    socketError = error;
    label.text = @"Clipboard helper failed to start";
  });
}
static ssize_t readExact(int fd, void *buffer, size_t count) {
  uint8_t *bytes = buffer;
  size_t offset = 0;
  while (offset < count) {
    ssize_t n = read(fd, bytes + offset, count - offset);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) return n;
    offset += (size_t)n;
  }
  return (ssize_t)offset;
}
static void startClipboard(void) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@".idroid-clip.sock"];
    struct sockaddr_un address = {0};
    address.sun_family = AF_UNIX;
    if (strlcpy(address.sun_path, path.fileSystemRepresentation, sizeof address.sun_path) >= sizeof address.sun_path) {
      reportSocketError(@"path too long");
      return;
    }
    signal(SIGPIPE, SIG_IGN);
    struct stat st;
    if (lstat(address.sun_path, &st) == 0) {
      if (!S_ISSOCK(st.st_mode) || st.st_uid != geteuid() || unlink(address.sun_path) != 0) {
        reportSocketError(@"cannot replace old socket");
        return;
      }
    } else if (errno != ENOENT) {
      reportSocketError([NSString stringWithFormat:@"inspect: %s", strerror(errno)]);
      return;
    }
    int server = socket(AF_UNIX, SOCK_STREAM, 0);
    if (server < 0) {
      reportSocketError([NSString stringWithFormat:@"socket: %s", strerror(errno)]);
      return;
    }
    if (bind(server, (struct sockaddr *)&address, sizeof address) != 0 ||
        chmod(address.sun_path, 0600) != 0 || listen(server, 4) != 0) {
      reportSocketError([NSString stringWithFormat:@"bind/chmod/listen: %s", strerror(errno)]);
      close(server);
      return;
    }
    for (;;) @autoreleasepool {
      int client = accept(server, NULL, NULL);
      if (client < 0) {
        if (errno == EINTR) continue;
        NSLog(@"Clipboard accept failed: %s", strerror(errno));
        break;
      }
      struct timeval timeout = {15, 0};
      setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
      uint8_t header[5];
      if (readExact(client, header, sizeof header) != sizeof header) {
        close(client);
        continue;
      }
      size_t length = ((size_t)header[1] << 24) | ((size_t)header[2] << 16) |
                      ((size_t)header[3] << 8) | header[4];
      char command = header[0];
      if ((command != 'W' && command != 'I') || !length || length > 16 * 1024 * 1024) {
        uint8_t status = 2;
        (void)write(client, &status, 1);
        close(client);
        continue;
      }
      NSMutableData *payload = [NSMutableData dataWithLength:length];
      if (!payload || readExact(client, payload.mutableBytes, length) != (ssize_t)length) {
        close(client);
        continue;
      }
      __block uint8_t status = 0;
      dispatch_sync(dispatch_get_main_queue(), ^{
        @try {
          if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
            status = 3;
            return;
          }
          UIPasteboard *board = UIPasteboard.generalPasteboard;
          if (board && command == 'W') {
            NSString *text = [[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
            if (text) {
              board.string = text;
              if ([text isEqualToString:board.string]) status = 1;
            }
          } else if (board && command == 'I') {
            UIImage *image = [UIImage imageWithData:payload];
            if (image) {
              board.image = image;
              if (board.image) status = 1;
            }
          }
        } @catch (NSException *exception) {
          NSLog(@"Clipboard request failed: %@", exception.name);
        }
      });
      dispatch_async(dispatch_get_main_queue(), ^{
        if (status == 3) return;
        label.text = status == 1
          ? @"Copied to iOS\nReturn to your previous app,\nthen press and hold to Paste"
          : @"Clipboard transfer failed";
      });
      (void)write(client, &status, 1);
      close(client);
    }
    close(server);
  });
}

@interface ClipDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation ClipDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
  startClipboard();
  return YES;
}
@end

@interface ClipSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation ClipSceneDelegate
- (void)donePressed {
  UIApplication *app = UIApplication.sharedApplication;
  SEL suspend = NSSelectorFromString(@"suspend");
  if ([app respondsToSelector:suspend]) {
    ((void (*)(id, SEL))objc_msgSend)(app, suspend);
  } else {
    label.text = @"Couldn't return to Home.\nUse the Home button above.";
  }
}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)options {
  if (![scene isKindOfClass:UIWindowScene.class]) return;
  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
  UIViewController *vc = [UIViewController new];
  vc.view.backgroundColor = UIColor.systemBackgroundColor;
  label = [[UILabel alloc] initWithFrame:vc.view.bounds];
  label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  label.textAlignment = NSTextAlignmentCenter;
  label.numberOfLines = 0;
  label.font = [UIFont systemFontOfSize:22 weight:UIFontWeightSemibold];
  label.text = socketError ? @"Clipboard helper failed to start" : @"iDroid Clip\nWaiting for Mac clipboard";
  [vc.view addSubview:label];
  UIButton *done = [UIButton buttonWithType:UIButtonTypeSystem];
  done.frame = CGRectMake(40, UIScreen.mainScreen.bounds.size.height - 120,
                          UIScreen.mainScreen.bounds.size.width - 80, 44);
  [done setTitle:@"Done — return to Home" forState:UIControlStateNormal];
  done.titleLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
  [done addTarget:self action:@selector(donePressed)
      forControlEvents:UIControlEventTouchUpInside];
  [vc.view addSubview:done];
  self.window.rootViewController = vc;
  [self.window makeKeyAndVisible];
}
@end
int main(int argc, char **argv) {
  @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(ClipDelegate.class)); }
}
