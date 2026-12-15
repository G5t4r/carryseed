// SPDX-License-Identifier: GPL-3.0-or-later

// The app installer: puts the apps the Android side unpacked from IPA files into iOS.
//
// The app (app/src/.../Installer.java) unpacks an IPA's Payload/ into the inbox,
// /private/var/mobile/Media/iDroidInbox/NAME (as NAME.part, renamed when whole), then writes
// a byte to the FIFO .wake there. This daemon waits on that FIFO and installs every whole
// entry of the inbox, oldest first; also when it starts, for what came while iOS was not
// running. Tracked jobs report to Android. Other senders see failures in an iOS alert.
// The host can also open installed apps through /dev/idroid-open-app, one bundle ID per line
// (and announce a new time zone with the line "-timezone", give the phone a position with
// "-location LATITUDE LONGITUDE ACCURACY" and take it away with "-location off", or remove an
// app installed here with "-uninstall BUNDLE_ID").
//
// How an app is installed: iOS 27's LaunchServices registers apps only for installd, and
// installd checks the signature an app came with (an IPA's own, or none, does not pass).
// What does: the bundle goes into a bundle container of containermanagerd's, the app gets
// its data container, and a rebuild of LaunchServices' database asks installd what is
// installed: it reports the bundles of its containers, ours too, and they are registered
// as user apps. Apps encrypted by the App Store (FairPlay) are refused: nothing here can
// decrypt them. Unsigned arm64 Mach-O binaries in the bundle are given an ad-hoc code
// signature (LC_CODE_SIGNATURE), because dyld refuses unsigned code even though ikernel
// accepts any signature. The main executables among them (the app's, its extensions') are
// signed as a development signature would sign them, with a team and the entitlements
// that make TEAM.BUNDLE_ID their keychain access group: securityd refuses keychain calls
// from a client whose entitlements name no access group (errSecMissingEntitlement).
//
// It also tells the app when the Home Screen is up (SpringBoard has finished starting, its
// Apple logo boot screen gone): it writes kHomeReady, which the app watches (HomeReady.java)
// to end its boot animation. The app removes the file before it boots iOS.
#import <CoreFoundation/CoreFoundation.h>
#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <notify.h>
#include <sys/stat.h>
#include <unistd.h>

#include "adhoc_sign.h"
#import "install_transaction.h"
#import "install_registration.h"
#import "network_check.h"

@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
- (BOOL)openApplicationWithBundleID:(NSString *)identifier;
- (BOOL)_LSPrivateRebuildApplicationDatabasesForSystemApps:(BOOL)system internal:(BOOL)internal user:(BOOL)user;
- (BOOL)openSensitiveURL:(NSURL*)url withOptions:(NSDictionary*)options;
- (BOOL)applicationIsInstalled:(NSString*)bundleID;
@end

@interface IDroidAXServer : NSObject
+ (instancetype)server;
- (BOOL)showControlCenter:(BOOL)show;
- (BOOL)showNotificationCenter:(BOOL)show;
@end

// CoreLocation's client of locationd's location simulation, what Xcode's "Simulate Location"
// drives on a phone through the developer service; locationd takes it from a client with
// com.apple.locationd.simulation. There is no GPS here: the host's position comes this way.
@interface CLSimulationManager : NSObject
- (void)clearSimulatedLocations;
- (void)appendSimulatedLocation:(CLLocation *)location;
- (void)flush;
- (void)startLocationSimulation;
- (void)stopLocationSimulation;
@end

@interface MCMContainer : NSObject
+ (instancetype)containerWithIdentifier:(NSString*)ident createIfNecessary:(BOOL)create existed:(BOOL*)existed error:(NSError**)error;
- (BOOL)destroyContainerWithError:(NSError**)error;
@property(readonly) NSURL* url;
@end

// CFUserNotification is marked unavailable on iOS in the SDK's headers; iOS's CoreFoundation
// has it (SpringBoard shows the alerts): the same symbol under a name of our own.
extern SInt32 displayNotice(CFTimeInterval timeout, CFOptionFlags flags, CFURLRef iconURL,
                                                  CFURLRef soundURL, CFURLRef localizationURL, CFStringRef alertHeader,
                                                  CFStringRef alertMessage, CFStringRef defaultButtonTitle)
    __asm__("_CFUserNotificationDisplayNotice");

static NSString* const kTransactions = @"/private/var/mobile/Library/iDroidInstallTransactions";
static NSString* const kInbox = @"/private/var/mobile/Media/iDroidInbox";
// (Not in /var/run, which the boot makes anew: the app watches the directory.)
static const char kHomeReady[] = "/private/var/idroid/home-ready";

// kHomeReady once SpringBoard says it has finished starting (written whole: the app sees it
// appear by its name).
static void watchHome(void) {
  static int token;
  notify_register_dispatch("com.apple.springboard.finishedstartup", &token,
                           dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(int t) {
    (void)t;
    mkdir("/private/var/idroid", 0755);
    char part[sizeof kHomeReady + 5];
    snprintf(part, sizeof part, "%s.part", kHomeReady);
    int fd = open(part, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    bool written = fd >= 0 && write(fd, "1\n", 2) == 2;
    if (fd >= 0 && close(fd) != 0) written = false;
    if (!written || rename(part, kHomeReady) != 0)
      NSLog(@"%s: %s", kHomeReady, strerror(errno));
    else
      NSLog(@"the Home Screen is up");
  });
}

// An alert on the iOS screen (it does not wait for the OK).
static void alert(NSString* title, NSString* message) {
  NSLog(@"%@: %@", title, message);
  displayNotice(0, 0 /* plain alert */, NULL, NULL, NULL, (__bridge CFStringRef)title,
                                  (__bridge CFStringRef)message, CFSTR("OK"));
}

// What is wrong with the app's executable, or nil: no 64-bit ARM code, or code the App
// Store encrypted (LC_ENCRYPTION_INFO_64 with a cryptid).
static NSString* executableProblem(NSString* path) {
  NSData* d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
  if (d.length < sizeof(struct mach_header_64)) return @"Its executable is missing.";
  const uint8_t* base = (const uint8_t*)d.bytes;
  NSMutableArray<NSNumber*>* slices = [NSMutableArray array];  // offsets of arm64 Mach-Os
  uint32_t magic = *(const uint32_t*)base;
  if (magic == FAT_CIGAM) {
    uint32_t n = OSSwapBigToHostInt32(((const struct fat_header*)base)->nfat_arch);
    const struct fat_arch* a = (const struct fat_arch*)(base + sizeof(struct fat_header));
    for (uint32_t i = 0; i < n && (const uint8_t*)(a + i + 1) <= base + d.length; ++i)
      if ((cpu_type_t)OSSwapBigToHostInt32(a[i].cputype) == CPU_TYPE_ARM64) [slices addObject:@(OSSwapBigToHostInt32(a[i].offset))];
  } else if (magic == MH_MAGIC_64 && ((const struct mach_header_64*)base)->cputype == CPU_TYPE_ARM64) {
    [slices addObject:@0];
  }
  if (!slices.count) return @"It has no 64-bit ARM code.";
  for (NSNumber* o in slices) {
    uint64_t at = o.unsignedLongLongValue;
    if (at + sizeof(struct mach_header_64) > d.length) return @"Its executable is cut short.";
    const struct mach_header_64* mh = (const struct mach_header_64*)(base + at);
    uint64_t end = at + sizeof *mh + mh->sizeofcmds;
    if (end > d.length) return @"Its executable is cut short.";
    at += sizeof *mh;
    for (uint32_t i = 0; i < mh->ncmds && at + sizeof(struct encryption_info_command_64) <= end; ++i) {
      const struct load_command* lc = (const struct load_command*)(base + at);
      if (lc->cmdsize < sizeof *lc) break;
      if (lc->cmd == LC_ENCRYPTION_INFO_64 && ((const struct encryption_info_command_64*)lc)->cryptid)
        return @"It is encrypted by the App Store. Only decrypted IPA files can be installed.";
      at += lc->cmdsize;
    }
  }
  return nil;
}

static NSURL* container(NSString* cls, NSString* bundleID, NSError** err) {
  BOOL existed = NO;
  return [[NSClassFromString(cls) containerWithIdentifier:bundleID createIfNecessary:YES existed:&existed error:err] url];
}

// Android stores a job record before publishing the payload. Preserve alerts for
// older hosts and for files put into the inbox directly.
static BOOL trackedInstall(NSString* entry) {
  NSString* job = [@"/private/var/idroid/install-jobs" stringByAppendingPathComponent:entry.lastPathComponent];
  return regularMarker(job);
}

static BOOL installReceipt(NSString* entry, NSString* stage, NSString* detail) {
  NSString* dir = [kInbox stringByAppendingPathComponent:@".results"];
  if (mkdir(dir.fileSystemRepresentation, 0700) && errno != EEXIST) return NO;
  if (!realDirectory(dir)) return NO;
  NSString* file = [dir stringByAppendingPathComponent:entry.lastPathComponent];
  NSString* text = [NSString stringWithFormat:@"%@\n%@", stage, detail ?: @""];
  return [text writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// A crash after the receipt rename but before retiring the transaction leaves a completed job.
static BOOL completedInstall(NSString* entry) {
  NSString* dir = [kInbox stringByAppendingPathComponent:@".results"];
  NSString* file = [dir stringByAppendingPathComponent:entry.lastPathComponent];
  if (!realDirectory(dir) || !regularMarker(file)) return NO;
  int fd = open(file.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
  if (fd < 0) return NO;
  char buf[32] = {0};
  ssize_t n = read(fd, buf, sizeof buf - 1);
  close(fd);
  if (n <= 0) return NO;
  return !strncmp(buf, "installed\n", 10) || !strncmp(buf, "invalid\n", 8) ||
         !strncmp(buf, "failed\n", 7) || !strncmp(buf, "restored\n", 9);
}

// The team of the apps signed here, the prefix of their application identifiers and keychain
// access groups. Fixed, so that an app keeps its keychain items across updates.
static const char kSideloadTeam[] = "IDROIDAPPS";

// The Info.plist of the bundle directory `dir` if it has one with a CFBundleIdentifier
// (cached per directory), else nil.
static NSDictionary* bundleInfo(NSString* dir, NSMutableDictionary<NSString*, id>* cache) {
  id cached = cache[dir];
  if (cached) return [cached isKindOfClass:NSDictionary.class] ? (NSDictionary*)cached : nil;
  NSData* data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"Info.plist"]];
  NSDictionary* info = data ? [NSPropertyListSerialization propertyListWithData:data
                                                                        options:NSPropertyListImmutable
                                                                         format:NULL
                                                                          error:nil] : nil;
  id bid = [info isKindOfClass:NSDictionary.class] ? info[@"CFBundleIdentifier"] : nil;
  BOOL ok = [bid isKindOfClass:NSString.class] && ((NSString*)bid).length > 0;
  cache[dir] = ok ? info : NSNull.null;
  return ok ? info : nil;
}

// Ad-hoc signs the Mach-O at `path` if it is unsigned. Its signing identifier is its parent
// bundle's CFBundleIdentifier if an Info.plist sits beside it, otherwise its own name. The
// main executable of an app or app extension bundle also gets the team and entitlements.
static enum AdhocSignResult signBinary(NSString* path, NSMutableDictionary<NSString*, id>* cache) {
  NSString* dir = path.stringByDeletingLastPathComponent;
  NSDictionary* info = bundleInfo(dir, cache);
  NSString* ident = info ? info[@"CFBundleIdentifier"] : path.lastPathComponent;
  id exe = info[@"CFBundleExecutable"];
  BOOL main = [exe isKindOfClass:NSString.class] && [exe isEqualToString:path.lastPathComponent] &&
              ([dir.pathExtension isEqualToString:@"app"] || [dir.pathExtension isEqualToString:@"appex"]);
  struct AdhocSignInfo sign = {ident.UTF8String, kSideloadTeam, NULL, 0, NULL, 0};
  uint8_t *xml = NULL, *der = NULL;
  if (main && !adhoc_app_entitlements(kSideloadTeam, ident.UTF8String, &xml, &sign.ents_xml_len, &der,
                                      &sign.ents_der_len))
    return ADHOC_SIGN_ERROR;
  sign.ents_xml = xml;
  sign.ents_der = der;
  enum AdhocSignResult result = adhoc_sign_file_info(path.fileSystemRepresentation, &sign);
  free(xml);
  free(der);
  if (main && result == ADHOC_SIGN_SIGNED)
    NSLog(@"%@: signed with the keychain access group %s.%@", path.lastPathComponent, kSideloadTeam, ident);
  return result;
}

// libproc (not in the iOS SDK's headers).
extern int proc_listallpids(void* buffer, int buffersize);
extern int proc_pidpath(int pid, void* buffer, uint32_t buffersize);

// Ends the processes running from an app's bundle container (the app and its extensions)
// before the bundle moves, as an iOS install or uninstall does: left running, an updated app
// would go on with the old build. dir: the container's resolved path.
static void endBundleProcesses(NSString* dir) {
  if (!dir.length) return;
  NSString* prefix = [dir stringByAppendingString:@"/"];
  static pid_t pids[8192];
  int n = proc_listallpids(pids, sizeof pids);
  int ended = 0;
  for (int i = 0; i < n && i < (int)(sizeof pids / sizeof pids[0]); ++i) {
    char path[PATH_MAX];
    if (pids[i] <= 1 || proc_pidpath(pids[i], path, sizeof path) <= 0) continue;
    NSString* p = @(path);
    if (([p hasPrefix:prefix] || [[@"/private" stringByAppendingString:p] hasPrefix:prefix]) && kill(pids[i], SIGKILL) == 0)
      ended++;
  }
  if (ended) {
    NSLog(@"%@: ended %d running process(es) of the app", dir.lastPathComponent, ended);
    usleep(200000);  // a moment for them to go
  }
}

static RegisterBundle const rebuildRegistration = ^BOOL(NSString* ident, NSString* path, BOOL required, NSDictionary* info) {
  LSApplicationWorkspace* ws = [NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace];
  NSDate* t0 = [NSDate date];
  BOOL rebuilt = [ws _LSPrivateRebuildApplicationDatabasesForSystemApps:YES internal:NO user:NO];
  BOOL present = [ws applicationIsInstalled:ident];
  NSLog(@"%@ LaunchServices rebuilt=%d present=%d in %.1f s", ident, rebuilt, present, -t0.timeIntervalSinceNow);
  return rebuilt && (present ? path && registeredAt(ident, path, info) : !required);
};

static BOOL canRetireInstall(NSString* entry) {
  if (regularMarker([entry stringByAppendingPathComponent:@".committed"])) return YES;
  return absent([entry stringByAppendingPathComponent:@".previous"]) &&
         (absent([entry stringByAppendingPathComponent:@".install.plist"]) ||
          regularMarker([entry stringByAppendingPathComponent:@".rolled-back"]));
}

// Once the bundle is safe, retire the whole job in one rename. A crash while removing
// the old files must not turn half a journal into a new installation on the next boot.
static BOOL retireInstall(NSString* entry) {
  if (!canRetireInstall(entry)) return NO;
  NSString* trash = [kTransactions stringByAppendingPathComponent:
      [@".retired-" stringByAppendingString:NSUUID.UUID.UUIDString]];
  if (!moveAside(entry, trash)) return NO;
  [NSFileManager.defaultManager removeItemAtPath:trash error:nil];
  return YES;
}

static NSString* recoverInstall(NSString* entry, NSString** name, ReportInstall report) {
  NSString* path = [entry stringByAppendingPathComponent:@".install.plist"];
  NSDictionary* j = installDictionary(path);
  NSString* ident = j[@"id"];
  if (![ident isKindOfClass:NSString.class] || !ident.length) {
    report(@"recovery", nil);
    return @"Cannot read the installation journal.";
  }
  *name = ident;
  BOOL previous = [j[@"old"] isKindOfClass:NSString.class] && [j[@"old"] length] > 0;
  if (!regularMarker([entry stringByAppendingPathComponent:@".rolled-back"])) {
    report(@"restoring", nil);
    BOOL existed = NO;
    NSURL* dir = [[NSClassFromString(@"MCMAppContainer") containerWithIdentifier:ident
                      createIfNecessary:NO existed:&existed error:nil] url];
    if (!dir || !restoreInstall(entry, j, dir.path, rebuildRegistration) || !markInstall(entry, @".rolled-back")) {
      report(@"recovery", nil);
      return @"Interrupted install. The installer will retry recovery on restart.";
    }
  }
  report(previous ? @"restored" : @"failed", nil);
  return previous ? @"Installation was interrupted. The previous app was restored." : @"Installation was interrupted.";
}

// Install or recover a claimed transaction. Only the daemon owns its journal and markers.
static NSString* installEntry(NSString* entry, NSString** name, NSSet* blocked, BOOL* deferred, ReportInstall report) {
  NSFileManager* fm = NSFileManager.defaultManager;
  if (regularMarker([entry stringByAppendingPathComponent:@".committed"])) return nil;
  if (!absent([entry stringByAppendingPathComponent:@".install.plist"]))
    return recoverInstall(entry, name, report);
  if (!absent([entry stringByAppendingPathComponent:@".previous"])) {
    report(@"recovery", nil);
    return @"Cannot recover the previous app without a journal.";
  }
  report(@"checking", nil);
  NSString* payload = [entry stringByAppendingPathComponent:@"input/Payload"];
  NSArray* apps = [[fm contentsOfDirectoryAtPath:payload error:nil]
      filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"pathExtension == 'app'"]];
  if (apps.count != 1 || !realDirectory(payload) || !appName(apps[0])) return @"The IPA file does not have one app in it.";
  NSString* app = [payload stringByAppendingPathComponent:apps[0]];
  if (!realDirectory(app)) return @"Invalid application directory.";
  *name = [apps[0] stringByDeletingPathExtension];
  // Info.plist in either format, binary or XML (what some tools that decrypt an IPA write): the
  // file's bytes through the parser that takes both, and its own words where it takes neither.
  NSError* why = nil;
  NSData* plist = [NSData dataWithContentsOfFile:[app stringByAppendingPathComponent:@"Info.plist"] options:0 error:&why];
  NSDictionary* info = plist ? [NSPropertyListSerialization propertyListWithData:plist options:NSPropertyListImmutable
                                                                         format:NULL error:&why] : nil;
  if (![info isKindOfClass:NSDictionary.class])
    return [NSString stringWithFormat:@"Its Info.plist cannot be read (%@).",
                                      why.localizedDescription ?: @"it is not a dictionary"];
  NSString* bundleID = info[@"CFBundleIdentifier"], *exe = info[@"CFBundleExecutable"];
  if (![bundleID isKindOfClass:NSString.class] || !bundleID.length || ![exe isKindOfClass:NSString.class] ||
      !exe.length || ![exe isEqualToString:exe.lastPathComponent])
    return @"Its Info.plist has no bundle identifier or executable.";
  if ([blocked containsObject:bundleID]) {
    *deferred = YES;
    report(@"waiting", nil);
    return nil;
  }
  id shown = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"];
  if ([shown isKindOfClass:NSString.class]) *name = shown;
  NSString* problem = executableProblem([app stringByAppendingPathComponent:exe]);
  if (problem) return problem;
  // What the Android side wrote is rw for its owner only: as an install leaves it.
  // dyld refuses unsigned Mach-O binaries even though ikernel accepts any signature, so
  // unsigned arm64 binaries (e.g. --no-codesign builds) get an ad-hoc signature here.
  chmod(app.fileSystemRepresentation, 0755);
  NSArray<NSString*>* entries = [[fm enumeratorAtPath:app] allObjects];
  NSMutableDictionary<NSString*, id>* infoCache = [NSMutableDictionary dictionary];
  infoCache[app] = info;
  unsigned signedCount = 0;
  NSString* signError = nil;
  for (NSString* rel in entries) {
    @autoreleasepool {
      NSString* full = [app stringByAppendingPathComponent:rel];
      chmod(full.fileSystemRepresentation, 0755);
      enum AdhocSignResult sr = signBinary(full, infoCache);
      if (sr == ADHOC_SIGN_SIGNED) {
        ++signedCount;
      } else if (sr == ADHOC_SIGN_ERROR) {
        NSLog(@"%@: failed to ad-hoc sign %@", bundleID, rel);
        signError = [NSString stringWithFormat:@"Could not ad-hoc sign %@.", rel];
        break;
      }
    }
  }
  if (signError) return signError;
  if (signedCount > 0) NSLog(@"%@: ad-hoc signed %u unsigned Mach-O binaries", bundleID, signedCount);

  report(@"moving", nil);
  NSError* err = nil;
  NSURL* bundle = container(@"MCMAppContainer", bundleID, &err);
  if (!bundle || !container(@"MCMAppDataContainer", bundleID, &err))
    return [NSString stringWithFormat:@"No container for it: %@", err.localizedDescription];
  char resolvedBundle[PATH_MAX];
  if (realpath(bundle.path.fileSystemRepresentation, resolvedBundle)) endBundleProcesses(@(resolvedBundle));
  LSApplicationWorkspace* ws = [NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace];
  return replaceInstall(entry, bundle.path, bundleID, apps[0], [ws applicationIsInstalled:bundleID],
                        info, rebuildRegistration, report);
}

// Preserve the original error across restarts, but never let a receipt skip journal recovery.
static NSString* installAndReport(NSString* entry, NSString** name, NSSet* blocked, BOOL* deferred) {
  BOOL tracked = trackedInstall(entry);
  if (tracked && completedInstall(entry) && canRetireInstall(entry)) return nil;
  __block NSString* stage = nil;
  ReportInstall report = ^(NSString* state, NSString* detail) {
    if ([state isEqual:stage]) return;
    stage = state;
    NSLog(@"%@ installation %@ %@", entry.lastPathComponent, state, detail ?: @"");
    // Write the outcome once, with the full error returned by installEntry.
    if (tracked && ![state isEqual:@"restored"] && ![state isEqual:@"failed"] && ![state isEqual:@"recovery"])
      installReceipt(entry, state, detail);
  };
  NSString* why = installEntry(entry, name, blocked, deferred, report);
  if (!tracked || *deferred) return why;
  if (!why) stage = @"installed";
  else if ([stage isEqual:@"checking"]) stage = @"invalid";
  else if ([stage isEqual:@"moving"]) stage = @"failed";
  if (why) NSLog(@"Cannot install %@: %@", *name, why);
  // Fall back to the iOS alert when Android cannot see the failure.
  return installReceipt(entry, stage, why) ? nil : why;
}

static void processClaim(NSString* entry, NSMutableSet* blocked) {
  NSString* name = entry.lastPathComponent;
  BOOL deferred = NO;
  NSString* why = installAndReport(entry, &name, blocked, &deferred);
  if (deferred) return;  // Leave the entire input intact for the next scan.
  if (!retireInstall(entry)) {
    NSString* journal = [entry stringByAppendingPathComponent:@".install.plist"];
    NSString* ident = installDictionary(journal)[@"id"];
    if ([ident isKindOfClass:NSString.class]) [blocked addObject:ident];
  }
  if (why) alert([NSString stringWithFormat:@"Cannot install “%@”", name], why);
}

// Installs and uninstalls never overlap: they share the bundle containers and LaunchServices.
static NSObject* installLock(void) {
  static NSObject* lock;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ lock = [NSObject new]; });
  return lock;
}

// Gives an emptied data container back the folders containermanagerd makes in a new one,
// owned by mobile as the app expects.
static BOOL emptyDataContainer(NSString* dir) {
  NSFileManager* fm = NSFileManager.defaultManager;
  for (NSString* name in [fm contentsOfDirectoryAtPath:dir error:nil]) {
    if ([name hasPrefix:@".com.apple.mobile_container_manager"]) continue;
    if (![fm removeItemAtPath:[dir stringByAppendingPathComponent:name] error:nil]) return NO;
  }
  for (NSString* sub in @[@"Documents", @"Library", @"Library/Caches", @"Library/Preferences", @"SystemData", @"tmp"]) {
    NSString* path = [dir stringByAppendingPathComponent:sub];
    if (mkdir(path.fileSystemRepresentation, 0755) != 0 || chown(path.fileSystemRepresentation, 501, 501) != 0)
      return NO;
  }
  return YES;
}

// "-uninstall BUNDLE_ID": an app this daemon installed, one in a bundle container of
// containermanagerd's (never a system app). Its .app leaves the container, LaunchServices
// forgets it in the same rebuild that registers apps (the app goes back if it does not),
// and its data container goes, or is emptied where containermanagerd cannot destroy it.
static NSString* uninstallApp(NSString* ident) {
  BOOL existed = NO;
  MCMContainer* bundle = [NSClassFromString(@"MCMAppContainer") containerWithIdentifier:ident
                             createIfNecessary:NO existed:&existed error:nil];
  // realpath, not stringByResolvingSymlinksInPath, which drops the leading /private.
  char resolved[PATH_MAX];
  NSString* dir = bundle.url.path && realpath(bundle.url.path.fileSystemRepresentation, resolved)
                      ? @(resolved) : nil;
  if (!existed || ![dir hasPrefix:@"/private/var/containers/Bundle/Application/"] || !realDirectory(dir))
    return @"It is not an app installed here.";
  NSString* app = nil;
  for (NSString* file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
    if (!appName(file) || !realDirectory([dir stringByAppendingPathComponent:file])) continue;
    if (app) return @"Unexpected contents in the bundle container.";
    app = file;
  }
  if (!app) return @"Its bundle container holds no app.";
  if (mkdir(kTransactions.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) return @"No room to set it aside.";
  endBundleProcesses(dir);
  NSString* from = [dir stringByAppendingPathComponent:app];
  NSString* aside = [kTransactions stringByAppendingPathComponent:
      [@".retired-" stringByAppendingString:NSUUID.UUID.UUIDString]];
  if (!moveAside(from, aside)) return @"Cannot move the app out of its container.";
  if (!rebuildRegistration(ident, nil, NO, nil)) {
    BOOL back = moveAside(aside, from);
    NSDictionary* info = installDictionary([from stringByAppendingPathComponent:@"Info.plist"]);
    if (back) rebuildRegistration(ident, from, YES, info);
    return back ? @"LaunchServices did not forget it; it stays installed." : @"LaunchServices did not forget it.";
  }
  [NSFileManager.defaultManager removeItemAtPath:aside error:nil];
  MCMContainer* data = [NSClassFromString(@"MCMAppDataContainer") containerWithIdentifier:ident
                           createIfNecessary:NO existed:&existed error:nil];
  if (existed && data) {
    NSError* why = nil;
    BOOL destroyed = [data respondsToSelector:@selector(destroyContainerWithError:)] &&
                     [data destroyContainerWithError:&why];
    if (!destroyed) {
      NSLog(@"%@: data container not destroyed (%@); emptying it", ident, why.localizedDescription ?: @"no API");
      if (!emptyDataContainer(data.url.path)) return @"The app is gone, but its data could not all be removed.";
    }
  }
  return nil;
}

static void scan(void) {
  NSFileManager* fm = NSFileManager.defaultManager;
  if (mkdir(kTransactions.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) return;
  if (!realDirectory(kTransactions)) return;
  NSMutableSet* blocked = [NSMutableSet set];
  NSMutableArray* ready = [NSMutableArray array];
  // 先恢复已领取的任务。恢复失败仅挂起相同标识符的更新。
  NSArray* claims = [fm contentsOfDirectoryAtPath:kTransactions error:nil];
  if (!claims) return;
  for (NSString* n in [claims sortedArrayUsingSelector:@selector(compare:)]) {
    NSString* entry = [kTransactions stringByAppendingPathComponent:n];
    if (!realDirectory(entry)) continue;
    if ([n hasPrefix:@".retired-"] && [[NSUUID alloc] initWithUUIDString:[n substringFromIndex:9]]) {
      [fm removeItemAtPath:entry error:nil];
    } else if (![n hasPrefix:@"."]) {
      if (!absent([entry stringByAppendingPathComponent:@".install.plist"])) {
        @autoreleasepool { processClaim(entry, blocked); }
      } else if (realDirectory([entry stringByAppendingPathComponent:@"input"])) {
        [ready addObject:entry];
      } else {
        rmdir(entry.fileSystemRepresentation);  // Empty wrapper left before the claim rename.
      }
    }
  }
  for (NSString* entry in ready) {
    @autoreleasepool { processClaim(entry, blocked); }
  }
  NSArray* names = [[fm contentsOfDirectoryAtPath:kInbox error:nil] sortedArrayUsingSelector:@selector(compare:)];
  for (NSString* n in names) {
    if ([n hasPrefix:@"."] || [n hasSuffix:@".part"]) continue;
    @autoreleasepool {
      NSString* drop = [kInbox stringByAppendingPathComponent:n];
      NSString* entry = [kTransactions stringByAppendingPathComponent:n];
      // Never consume an old build's outstanding backup as a new inbox submission.
      if (!absent([drop stringByAppendingPathComponent:@".previous"])) continue;
      if (claimInstall(drop, entry)) processClaim(entry, blocked);
    }
  }
}

// Only fixed actions and Settings pages are accepted.
static void runAction(char command) {
  if (command == 'D') { checkNetwork(); return; }
  if (command == 'C' || command == 'N') {
    // SpringBoard presents these in the current interface orientation, without touching the app.
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      dlopen("/System/Library/PrivateFrameworks/AccessibilityUtilities.framework/AccessibilityUtilities", RTLD_LAZY);
    });
    Class cls = NSClassFromString(@"AXSpringBoardServer");
    IDroidAXServer *server = [cls respondsToSelector:@selector(server)] ? [cls server] : nil;
    BOOL ok = command == 'C'
        ? ([server respondsToSelector:@selector(showControlCenter:)] && [server showControlCenter:YES])
        : ([server respondsToSelector:@selector(showNotificationCenter:)] && [server showNotificationCenter:YES]);
    if (!ok) alert(@"Guest quick actions", @"SpringBoard could not open the requested center.");
    return;
  }
  if (command=='E') {
    void *ax=dlopen("/usr/lib/libAccessibility.dylib",RTLD_LAZY);
    void (*enable)(Boolean)=ax?dlsym(ax,"_AXSAssistiveTouchSetEnabled"):NULL;
    if (enable) {
      // The bridge runs as root. Apply the preference to the mobile session as well.
      CFStringRef domain=CFSTR("com.apple.Accessibility"), user=CFSTR("mobile");
      for (NSString *key in @[@"AssistiveTouchEnabled", @"AssistiveTouchUIEnabled"])
        CFPreferencesSetValue((__bridge CFStringRef)key,kCFBooleanTrue,domain,user,kCFPreferencesAnyHost);
      CFPreferencesSynchronize(domain,user,kCFPreferencesAnyHost);
      enable(true);
      void (*enableUI)(Boolean)=dlsym(ax,"_AXSAssistiveTouchSetUIEnabled");
      if(enableUI) enableUI(true);
      CFStringRef *changed=(CFStringRef*)dlsym(ax,"kAXSAssistiveTouchEnabledNotification");
      if(changed && *changed) CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),*changed,NULL,NULL,true);
      return;
    }
    command='A'; // An older firmware may expose only the Settings pane.
  }
  NSString *page = command=='W' ? @"WIFI" : command=='L' ? @"Privacy&path=LOCATION" : command=='A' ? @"ACCESSIBILITY&path=TOUCH_REACHABILITY_TITLE/AIR_TOUCH_TITLE" : nil;
  if (!page) return;
  NSURL *url = [NSURL URLWithString:[@"prefs:root=" stringByAppendingString:page]];
  LSApplicationWorkspace *ws=[NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace];
  BOOL ok=[ws respondsToSelector:@selector(openSensitiveURL:withOptions:)] && [ws openSensitiveURL:url withOptions:@{}];
  if(!ok) {
    void *framework=dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices",RTLD_LAZY);
    Boolean (*openSettingsURL)(CFURLRef,Boolean)=framework?dlsym(framework,"SBSOpenSensitiveURLAndUnlock"):NULL;
    if(openSettingsURL) {
      openSettingsURL((__bridge CFURLRef)url, false);
    }
  }
}

// Open an app as the Mac's "Open" asks, unlocking iOS first as a phone does for an app opened
// from outside while it is locked (LSApplicationWorkspace's open leaves it behind the Lock
// Screen, where it never comes up): FrontBoard's system service with its unlock option. NO when
// FrontBoardServices is not there to ask; the result is only logged.
@interface FBSSystemService : NSObject
+ (instancetype)sharedService;
- (void)openApplication:(NSString *)bundleID options:(NSDictionary *)options
             withResult:(void (^)(NSError *))result;
@end

static BOOL openUnlocking(NSString *bid) {
  static void *framework;
  if (!framework)
    framework = dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_LAZY);
  NSString *__unsafe_unretained const *unlock = framework
      ? (NSString *__unsafe_unretained const *)dlsym(framework, "FBSOpenApplicationOptionKeyUnlockDevice") : NULL;
  Class service = NSClassFromString(@"FBSSystemService");
  if (!unlock || !*unlock || ![service respondsToSelector:@selector(sharedService)]) return NO;
  [[service sharedService] openApplication:bid options:@{*unlock: @YES} withResult:^(NSError *error) {
    if (error) NSLog(@"open %@: %@", bid, error);
  }];
  return YES;
}

// A single reader feeds this parser. Keep partial lines across reads and discard
// the rest of a bad line through its newline, even if its suffix is a valid ID.
// "-location LATITUDE LONGITUDE ACCURACY" (degrees, metres) or "-location off". The position
// stays until the next: locationd hands it to every client that asks, as a fix of now.
static void setLocation(const char *args) {
  static CLSimulationManager *manager;
  if (!manager) manager = [NSClassFromString(@"CLSimulationManager") new];
  if (!manager) {
    NSLog(@"location: no CLSimulationManager");
    return;
  }
  double latitude, longitude, accuracy;
  char end;
  if (!strcmp(args, "off")) {
    [manager stopLocationSimulation];
    [manager clearSimulatedLocations];
    [manager flush];
    NSLog(@"location: none");
    return;
  }
  if (sscanf(args, "%lf %lf %lf%c", &latitude, &longitude, &accuracy, &end) != 3 ||
      !CLLocationCoordinate2DIsValid(CLLocationCoordinate2DMake(latitude, longitude)) ||
      !(accuracy > 0 && accuracy < 100000)) {
    NSLog(@"location: bad position");
    return;
  }
  CLLocation *location = [[CLLocation alloc]
      initWithCoordinate:CLLocationCoordinate2DMake(latitude, longitude) altitude:0
      horizontalAccuracy:accuracy verticalAccuracy:-1 timestamp:NSDate.date];
  [manager stopLocationSimulation];
  [manager clearSimulatedLocations];
  [manager appendSimulatedLocation:location];
  [manager flush];
  [manager startLocationSimulation];
  NSLog(@"location: set (accuracy %.0f m)", accuracy);
}

// libSystem's request to launchd for a shut down or restart (what halt(8) calls).
extern int reboot3(uint64_t howto, ...);
#define RB_HALT 0x08  // <sys/reboot.h> (macOS SDK; not in the iOS SDK): halt, do not reboot

static void openAppByte(char c) {
  static char line[256];
  static size_t len;
  if (c != '\n') {
    if (len < 255 && ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                      (c >= '0' && c <= '9') || c == '.' || c == '-' || c == ' '))
      line[len++] = c;
    else
      len = sizeof line;
    return;
  }
  size_t n = len;
  len = 0;
  if (!n || n == sizeof line) return;
  line[n] = 0;
  // "-timezone" (no bundle ID starts with '-'): the host has pointed the zone links at
  // another zone. Post what Settings posts when it sets the time zone, so that libc and
  // CFTimeZone read the zone again and the status bar's clock follows.
  if (!strcmp(line, "-timezone")) {
    notify_post("com.apple.system.timezone");
    notify_post("SignificantTimeChangeNotification");
    NSLog(@"time zone changed by the host");
    return;
  }
  if (!strncmp(line, "-location ", 10)) {
    setLocation(line + 10);
    return;
  }
  // "-shutdown": the Mac is quitting. Shut iOS down the way its Power Off does: launchd stops
  // its jobs and calls reboot(RB_HALT), which ends the system (ikernel), and then the VM.
  if (!strcmp(line, "-shutdown")) {
    NSLog(@"shutting down for the host");
    if (reboot3(RB_HALT) != 0) NSLog(@"reboot3: %s", strerror(errno));
    return;
  }
  if (!strncmp(line, "-uninstall ", 11)) {
    NSString* ident = [NSString stringWithUTF8String:line + 11];
    NSString* why;
    @synchronized(installLock()) { why = uninstallApp(ident); }
    NSLog(@"uninstall %@: %@", ident, why ?: @"removed");
    return;
  }
  NSString *bid = [NSString stringWithUTF8String:line];
  LSApplicationWorkspace *ws = [NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace];
  if (![ws applicationIsInstalled:bid])
    NSLog(@"open %@: not installed", bid);
  else if (openUnlocking(bid))
    NSLog(@"open %@: asked FrontBoard", bid);
  else
    NSLog(@"open %@: %@", bid, [ws openApplicationWithBundleID:bid] ? @"opened" : @"failed");
}

// The host closes its writer after each action. Keep a reader alive across every
// handover so a second writer can never drop a command into a disappearing pipe.
static void watchControls(const char *path, void (*consume)(char)) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    struct pollfd p = {open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC), POLLIN, 0};
    while (p.fd >= 0) {
      if (poll(&p, 1, -1) < 0) {
        if (errno == EINTR) continue;
        break;
      }
      if (p.revents & (POLLERR | POLLNVAL)) break;
      if (p.revents & POLLIN) {
        char commands[64];
        ssize_t n = read(p.fd, commands, sizeof commands);
        if (n < 0 && errno != EINTR && errno != EAGAIN) break;
        for (ssize_t i = 0; i < n; ++i) @autoreleasepool { consume(commands[i]); }
      }
      if (p.revents & POLLHUP) {
        // A fresh Linux FIFO reader waits for the next writer without polling the old HUP.
        // Open it before closing the old one: unread bytes stay in the same kernel pipe.
        int next;
        do { next = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC); } while (next < 0 && errno == EINTR);
        close(p.fd);
        p.fd = next;
      }
    }
    if (p.fd >= 0) close(p.fd);
    NSLog(@"%s reader stopped", path);
  });
}

int main(void) {
  @autoreleasepool {
    dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY);
    watchControls("/dev/idroid-quick-actions", runAction);
    watchControls("/dev/idroid-open-app", openAppByte);
    watchHome();  // first: SpringBoard may finish while the inbox is scanned
    dlopen("/System/Library/PrivateFrameworks/MobileContainerManager.framework/MobileContainerManager", RTLD_NOW);
    [NSFileManager.defaultManager createDirectoryAtPath:kInbox withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* wake = [kInbox stringByAppendingPathComponent:@".wake"];
    struct stat st;
    if (lstat(wake.fileSystemRepresentation, &st) != 0 || !S_ISFIFO(st.st_mode)) {
      unlink(wake.fileSystemRepresentation);
      mkfifo(wake.fileSystemRepresentation, 0666);
    }
    // Read and write: there is always a writer (this), so a read waits instead of ending.
    int fd = open(wake.fileSystemRepresentation, O_RDWR | O_CLOEXEC);
    if (fd < 0) NSLog(@"%@: %s; looking every 10 s", wake, strerror(errno));
    while (true) {
      @synchronized(installLock()) { scan(); }
      char buf[64];
      if (fd < 0) sleep(10);
      else {
        ssize_t n = read(fd, buf, sizeof buf);
        if (n < 0 && errno != EINTR) return 1;  // launchd starts it again
        // Guest apps can write the IPA inbox, so it can only open our own app and never carries text.
        // Only the host can write open-app.fifo, and ikernel gives its read end only to this daemon.
        if (n > 0 && memchr(buf, 'C', n)) @autoreleasepool {
          LSApplicationWorkspace *ws = [NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace];
          if ([ws respondsToSelector:@selector(openApplicationWithBundleID:)])
            [ws openApplicationWithBundleID:@"dev.idroid.clip"];
        }
      }
    }
  }
}
