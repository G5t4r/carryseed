// SPDX-License-Identifier: GPL-3.0-or-later
// Synchronizes rootless /private/var/jb/Applications/*.app bundles into containermanagerd
// bundle containers and LaunchServices, with atomic staging, code-signing verification, and
// rollback on registration failure. Included by idroid-installd.m and tests/guest/installtxn.m.
//
// In place (what idroid-installd asks for): once registered, a package's app runs from the
// packages' own Applications, as it does on a device, and not from the copy. A package's root
// daemon may name its clients by that path (Irisin's irisind admits only executables inside
// the packages' root, and turns a copy in a bundle container away). This firmware's
// LaunchServices registers only what a rebuild finds in the bundle containers, and a rebuild
// skips a link there. So the copy is what gets registered, and between rebuilds it waits in
// the container's .jb-inplace while a link to the package's app stands in its place
// (jbLinkApps, a few seconds after a rebuild); before anything rebuilds, the copies go back
// (jbMaterializeApps).
#ifndef IDROID_JB_SYNC_H
#define IDROID_JB_SYNC_H

#import <Foundation/Foundation.h>
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>

#include "adhoc_sign.h"
#import "install_transaction.h"

typedef NSURL* (^JBContainerLookup)(NSString* bundleID, NSError** err);
typedef enum AdhocSignResult (^JBSignBinary)(NSString* binaryPath, NSMutableDictionary<NSString*, id>* infoCache);
typedef BOOL (^JBIsInstalled)(NSString* bundleID, NSString* expectedPath, NSDictionary* info);

// The installer lock covers both this check and the swap. A disabled bootstrap
// retains ownership until a package removal has been reconciled.
static inline NSString* replaceIPA(NSString* tracking, NSString* entry, NSString* dir,
                                   NSString* ident, NSString* next, BOOL registered,
                                   NSDictionary* info, RegisterBundle rebuild, ReportInstall report) {
  if (!absent(tracking)) {
    NSDictionary* owners = installDictionary(tracking);
    if (![owners isKindOfClass:NSDictionary.class])
      return @"Cannot check Sileo package ownership. Retry after restarting the guest.";
    if (owners[ident])
      return @"Sileo manages this app. Remove it in Sileo before installing the IPA.";
  }
  return replaceInstall(entry, dir, ident, next, registered, info, rebuild, report);
}

// Atomically installs the peer-authenticated idroid-pkgclient binary at dstPath, sets mode 0755,
// and signs it via signFn. Returns NO on any read, write, chmod, signing, or rename failure.
static inline BOOL installPkgClientBinaryAt(NSString* dstPath, NSString* clientSrcPath,
                                            JBSignBinary signFn,
                                            NSMutableDictionary<NSString*, id>* infoCache) {
  if (!dstPath.length || !clientSrcPath.length) return NO;
  NSData* client = [NSData dataWithContentsOfFile:clientSrcPath];
  if (!client.length) return NO;
  NSData* existing = [NSData dataWithContentsOfFile:dstPath];
  if (existing && [existing isEqualToData:client]) {
    if (chmod(dstPath.fileSystemRepresentation, 0755) != 0) return NO;
    if (signFn && signFn(dstPath, infoCache) == ADHOC_SIGN_ERROR) return NO;
    return YES;
  }
  NSString* tmp = [dstPath stringByAppendingString:@".new"];
  unlink(tmp.fileSystemRepresentation);
  if (![client writeToFile:tmp atomically:NO]) {
    unlink(tmp.fileSystemRepresentation);
    return NO;
  }
  if (chmod(tmp.fileSystemRepresentation, 0755) != 0) {
    unlink(tmp.fileSystemRepresentation);
    return NO;
  }
  if (signFn && signFn(tmp, infoCache) == ADHOC_SIGN_ERROR) {
    unlink(tmp.fileSystemRepresentation);
    return NO;
  }
  if (rename(tmp.fileSystemRepresentation, dstPath.fileSystemRepresentation) != 0) {
    unlink(tmp.fileSystemRepresentation);
    return NO;
  }
  return YES;
}

// A container's link to an app in the packages' Applications (target nil: to anywhere).
static inline BOOL jbLinkTo(NSString* path, NSString* target) {
  struct stat st;
  if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISLNK(st.st_mode)) return NO;
  NSString* to = [NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:path error:nil];
  return target ? [to isEqualToString:target] : to.length > 0;
}

static inline void extractTrackedJBEntry(id raw, NSString* jbAppsDir, NSString** outContainer,
                                         NSString** outSource, NSString** outApp) {
  *outContainer = nil;
  *outSource = nil;
  *outApp = nil;
  if ([raw isKindOfClass:NSDictionary.class]) {
    NSDictionary* d = (NSDictionary*)raw;
    if ([d[@"container"] isKindOfClass:NSString.class]) *outContainer = d[@"container"];
    if ([d[@"source"] isKindOfClass:NSString.class]) *outSource = d[@"source"];
    if ([d[@"app"] isKindOfClass:NSString.class]) *outApp = d[@"app"];
    if (!(*outSource).length && (*outApp).length && jbAppsDir.length)
      *outSource = [jbAppsDir stringByAppendingPathComponent:*outApp];
  } else if ([raw isKindOfClass:NSString.class]) {
    *outContainer = (NSString*)raw;
  }
}

// Hash the source, never the staged copy whose executable may have grown during signing.
// Include names, kinds and link targets, and do not follow links out of the bundle.
static NSData* jbDigest(NSData* data) {
  if (!data) return nil;
  uint8_t bytes[32];
  adhoc_sha256(data.bytes, data.length, bytes);
  return [NSData dataWithBytes:bytes length:sizeof bytes];
}

static NSData* jbFingerprint(NSString* path) {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSArray* entries = [fm contentsOfDirectoryAtPath:path error:nil];
  if (!entries) return nil;
  NSMutableData* tree = [NSMutableData data];
  for (NSString* name in [entries sortedArrayUsingSelector:@selector(compare:)]) {
    @autoreleasepool {
      NSString* child = [path stringByAppendingPathComponent:name];
      struct stat st;
      if (lstat(child.fileSystemRepresentation, &st)) return nil;
      NSData* digest = nil;
      if (S_ISDIR(st.st_mode)) digest = jbFingerprint(child);
      else if (S_ISLNK(st.st_mode))
        digest = jbDigest([[fm destinationOfSymbolicLinkAtPath:child error:nil] dataUsingEncoding:NSUTF8StringEncoding]);
      else if (S_ISREG(st.st_mode))
        digest = jbDigest([NSData dataWithContentsOfFile:child options:NSDataReadingMappedIfSafe error:nil]);
      if (!digest) return nil;
      [tree appendData:jbDigest([name dataUsingEncoding:NSUTF8StringEncoding])];
      [tree appendBytes:&st.st_mode length:sizeof st.st_mode];
      [tree appendData:digest];
    }
  }
  return jbDigest(tree);
}

// Restart between the backup rename and publication. Prefer restoring an absent
// bundle. A conflicting live copy may retire its backup only after registration.
static BOOL recoverJBBackup(NSString* dir, NSString* bundleID, RegisterBundle rebuild, JBIsInstalled installed) {
  if (absent(dir)) return YES;
  if (!realDirectory(dir)) return NO;
  NSFileManager* fm = NSFileManager.defaultManager;
  NSArray* entries = [fm contentsOfDirectoryAtPath:dir error:nil];
  if (!entries) return NO;
  for (NSString* name in entries) {
    if (!appName(name)) return NO;
    NSString* backup = [dir stringByAppendingPathComponent:name];
    NSString* live = [dir.stringByDeletingLastPathComponent stringByAppendingPathComponent:name];
    if (!realDirectory(backup)) return NO;
    // The package may rename Old.app to New.app without changing the bundle ID.
    NSString* container = dir.stringByDeletingLastPathComponent;
    NSArray* children = [fm contentsOfDirectoryAtPath:container error:nil];
    if (!children) return NO;
    BOOL published = NO;
    for (NSString* child in children) {
      if (!appName(child)) continue;
      NSString* candidate = [container stringByAppendingPathComponent:child];
      if (!realDirectory(candidate)) continue;
      NSDictionary* info = installDictionary([candidate stringByAppendingPathComponent:@"Info.plist"]);
      if (![info[@"CFBundleIdentifier"] isEqual:bundleID]) continue;
      if (installed && installed(bundleID, candidate, info)) {
        published = YES;
        break;
      }
      // Move an unpublished replacement back to staging before restoring the original.
      NSString* staging = [container stringByAppendingPathComponent:@".jb-staging"];
      if (![fm createDirectoryAtPath:staging withIntermediateDirectories:NO attributes:nil error:nil] &&
          !realDirectory(staging)) return NO;
      if (!moveAside(candidate, [staging stringByAppendingPathComponent:child])) return NO;
    }
    if (published) {
      if (![fm removeItemAtPath:backup error:nil]) return NO;
      continue;
    }
    if (!moveAside(backup, live)) return NO;
    NSDictionary* old = installDictionary([live stringByAppendingPathComponent:@"Info.plist"]);
    if (rebuild && (!old || !rebuild(bundleID, live, YES, old))) {
      (void)moveAside(live, backup);
      return NO;
    }
  }
  return rmdir(dir.fileSystemRepresentation) == 0;
}

static inline BOOL saveJBOwners(NSString* path, NSDictionary* records) {
  NSString* parent = path.stringByDeletingLastPathComponent;
  if (parent.length)
    [NSFileManager.defaultManager createDirectoryAtPath:parent withIntermediateDirectories:YES
                                             attributes:nil error:nil];
  NSData* out = [NSPropertyListSerialization dataWithPropertyList:records
                                                          format:NSPropertyListBinaryFormat_v1_0
                                                         options:0 error:nil];
  return [out writeToFile:path atomically:YES];
}

// An app with extensions runs in place another way: the name in the container is a directory
// of links, one to each thing in the package's app, around the copy's own PlugIns. Extensions
// then run from the container, where LaunchServices registered them: one started through a
// link to the whole app is a process of the package's file, for which LaunchServices has no
// record, and ExtensionFoundation ends it at once ("Invalid bundle record for current
// process"; a widget never drew). The app itself still runs from the package, through the
// link that its executable is.
static inline BOOL jbMixedApp(NSString* live) {
  struct stat st;
  return realDirectory(live) &&
         lstat([live stringByAppendingPathComponent:@"Info.plist"].fileSystemRepresentation, &st) == 0 &&
         S_ISLNK(st.st_mode);
}

// Undoes jbMixApp: the extensions go back into the copy, and the directory of links goes.
// Nothing but links and PlugIns is ever in it; anything else stops this and is left alone.
static inline void jbUnmixApp(NSString* live, NSString* copy) {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSString* plugins = [live stringByAppendingPathComponent:@"PlugIns"];
  NSString* back = [copy stringByAppendingPathComponent:@"PlugIns"];
  if (realDirectory(plugins)) {
    if (!absent(back) || !moveAside(plugins, back)) return;
  }
  for (NSString* name in [fm contentsOfDirectoryAtPath:live error:nil]) {
    NSString* entry = [live stringByAppendingPathComponent:name];
    struct stat st;
    if (lstat(entry.fileSystemRepresentation, &st) != 0 || !S_ISLNK(st.st_mode)) return;
    unlink(entry.fileSystemRepresentation);
  }
  rmdir(live.fileSystemRepresentation);
}

static inline BOOL jbMixApp(NSString* live, NSString* copy, NSString* source) {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSArray<NSString*>* names = [fm contentsOfDirectoryAtPath:source error:nil];
  if (!names.count || mkdir(live.fileSystemRepresentation, 0755) != 0) return NO;
  BOOL ok = YES;
  for (NSString* name in names) {
    if ([name isEqualToString:@"PlugIns"]) continue;
    if (symlink([source stringByAppendingPathComponent:name].fileSystemRepresentation,
                [live stringByAppendingPathComponent:name].fileSystemRepresentation) != 0) {
      ok = NO;
      break;
    }
  }
  ok = ok && jbMixedApp(live) &&
       moveAside([copy stringByAppendingPathComponent:@"PlugIns"], [live stringByAppendingPathComponent:@"PlugIns"]);
  if (!ok) jbUnmixApp(live, copy);
  return ok && realDirectory(live);
}

// The tracked apps' containers go back to holding their copies, for a rebuild or for the
// transaction below, which both know only directories. A link whose copy is gone is removed:
// the next synchronization stages the app again.
static inline void jbMaterializeApps(NSString* trackingPlistPath) {
  NSDictionary* tracked = installDictionary(trackingPlistPath);
  if (![tracked isKindOfClass:NSDictionary.class]) return;
  for (NSString* ident in tracked) {
    NSString *container = nil, *source = nil, *app = nil;
    extractTrackedJBEntry(tracked[ident], nil, &container, &source, &app);
    if (!container.length || !appName(app)) continue;
    NSString* live = [container stringByAppendingPathComponent:app];
    NSString* keep = [container stringByAppendingPathComponent:@".jb-inplace"];
    NSString* copy = [keep stringByAppendingPathComponent:app];
    if (jbLinkTo(live, nil)) unlink(live.fileSystemRepresentation);
    if (jbMixedApp(live)) {
      if (realDirectory(copy)) jbUnmixApp(live, copy);
      else [NSFileManager.defaultManager removeItemAtPath:live error:nil];  // as a link whose copy is gone
    }
    if (absent(live) && realDirectory(copy)) (void)moveAside(copy, live);
    if (realDirectory(keep) && rmdir(keep.fileSystemRepresentation) != 0 && realDirectory(live))
      [NSFileManager.defaultManager removeItemAtPath:keep error:nil];  // a stale second copy
  }
}

// The tracked apps whose packages are there run in place from now on: each copy steps aside
// into .jb-inplace and a link to the package's app takes its name. LaunchServices keeps the
// registration it made of the copy, and what it starts through the link is the package's.
// Only the apps in `ready` (nil: all of them) are linked: the Home Screen has to have taken
// an app in from its copy first, or it does not show or open it until it restarts. Returns
// how many apps still wait for that.
static inline NSUInteger jbLinkApps(NSString* trackingPlistPath, NSSet<NSString*>* ready) {
  NSDictionary* tracked = installDictionary(trackingPlistPath);
  if (![tracked isKindOfClass:NSDictionary.class]) return 0;
  NSUInteger waiting = 0;
  for (NSString* ident in tracked) {
    NSString *container = nil, *source = nil, *app = nil;
    extractTrackedJBEntry(tracked[ident], nil, &container, &source, &app);
    if (!container.length || !appName(app) || !source.length || !realDirectory(source)) continue;
    NSString* live = [container stringByAppendingPathComponent:app];
    NSString* keep = [container stringByAppendingPathComponent:@".jb-inplace"];
    NSString* copy = [keep stringByAppendingPathComponent:app];
    if (!realDirectory(live) || !absent(copy)) continue;
    if (ready && ![ready containsObject:ident]) {
      waiting++;
      continue;
    }
    if (mkdir(keep.fileSystemRepresentation, 0755) != 0 && !realDirectory(keep)) continue;
    if (!moveAside(live, copy)) continue;
    if (realDirectory([copy stringByAppendingPathComponent:@"PlugIns"]) && jbMixApp(live, copy, source)) continue;
    if (!absent(live)) {  // a mix that could not be undone: the app runs from its copy
      NSLog(@"JB app %@: its container holds something unexpected; it runs from its copy", ident);
      continue;
    }
    if (symlink(source.fileSystemRepresentation, live.fileSystemRepresentation) != 0) {
      NSLog(@"JB app %@: cannot link to %@ (%s); it runs from its copy", ident, source, strerror(errno));
      (void)moveAside(copy, live);
      (void)rmdir(keep.fileSystemRepresentation);
    }
  }
  return waiting;
}

// roothide: a copy of an app from the jbroot keeps finding it. Its ".jbroot" links lead back
// up to the jbroot by relative paths that end elsewhere once copied, so each becomes the
// jbroot's own path (libroothide finds the jbroot from where its libraries really are).
static inline BOOL relinkJBRoot(NSString* app, NSString* jbroot) {
  NSFileManager* fm = NSFileManager.defaultManager;
  for (NSString* rel in [[fm enumeratorAtPath:app] allObjects]) {
    if (![rel.lastPathComponent isEqualToString:@".jbroot"]) continue;
    NSString* link = [app stringByAppendingPathComponent:rel];
    struct stat st;
    if (lstat(link.fileSystemRepresentation, &st) != 0 || !S_ISLNK(st.st_mode)) continue;
    if (unlink(link.fileSystemRepresentation) != 0 || symlink(jbroot.fileSystemRepresentation, link.fileSystemRepresentation) != 0)
      return NO;
  }
  NSString* top = [app stringByAppendingPathComponent:@".jbroot"];
  struct stat st;
  if (lstat(top.fileSystemRepresentation, &st) != 0 && symlink(jbroot.fileSystemRepresentation, top.fileSystemRepresentation) != 0)
    return NO;
  return YES;
}

static inline void syncJailbreakAppsIn(NSString* jbAppsDir, NSString* trackingPlistPath,
                                       NSString* pkgClientSrcPath, JBContainerLookup lookupContainer,
                                       JBSignBinary signFn, RegisterBundle rebuild,
                                       JBIsInstalled isInstalled, NSString* jbroot);

// The same, for apps that run in place (see the top of this file). rebuild must be the bare
// rebuild: the copies are all in their containers while this runs, and still are when it
// returns. The caller links them (jbLinkApps) a little later: SpringBoard takes a moment to
// take in an app a rebuild has just registered, and one whose copy has already become a link
// by then gets no icon until SpringBoard starts again.
static inline void syncJailbreakAppsInPlace(NSString* jbAppsDir, NSString* trackingPlistPath,
                                            NSString* pkgClientSrcPath, JBContainerLookup lookupContainer,
                                            JBSignBinary signFn, RegisterBundle rebuild,
                                            JBIsInstalled isInstalled, NSString* jbroot) {
  jbMaterializeApps(trackingPlistPath);
  syncJailbreakAppsIn(jbAppsDir, trackingPlistPath, pkgClientSrcPath, lookupContainer, signFn, rebuild,
                      isInstalled, jbroot);
  // What runs is now the package's own files: sign there what the copy's signing found
  // unsigned. (A signed file is left as it is, so the records' digests of the sources hold
  // from the second pass on; the first re-stages the app once.)
  NSFileManager* fm = NSFileManager.defaultManager;
  NSDictionary* tracked = installDictionary(trackingPlistPath);
  if (signFn && [tracked isKindOfClass:NSDictionary.class]) {
    for (NSString* ident in tracked) {
      NSString *container = nil, *source = nil, *app = nil;
      extractTrackedJBEntry(tracked[ident], jbAppsDir, &container, &source, &app);
      NSDictionary* info = source.length ? installDictionary([source stringByAppendingPathComponent:@"Info.plist"]) : nil;
      if (![info isKindOfClass:NSDictionary.class] || !realDirectory(source)) continue;
      NSMutableDictionary<NSString*, id>* cache = [NSMutableDictionary dictionary];
      cache[source] = info;
      for (NSString* rel in [[fm enumeratorAtPath:source] allObjects]) {
        @autoreleasepool {
          NSString* full = [source stringByAppendingPathComponent:rel];
          struct stat st;
          if (lstat(full.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) continue;
          if (signFn(full, cache) == ADHOC_SIGN_ERROR) NSLog(@"JB app %@: cannot sign %@ in place", ident, rel);
        }
      }
    }
  }
}

static inline void syncJailbreakApps(NSString* jbAppsDir, NSString* trackingPlistPath,
                                     NSString* pkgClientSrcPath, JBContainerLookup lookupContainer,
                                     JBSignBinary signFn, RegisterBundle rebuild,
                                     JBIsInstalled isInstalled) {
  syncJailbreakAppsIn(jbAppsDir, trackingPlistPath, pkgClientSrcPath, lookupContainer, signFn, rebuild,
                      isInstalled, nil);
}

// jbroot: roothide's, whose apps' copies get relinked to it (relinkJBRoot); nil for rootless.
static inline void syncJailbreakAppsIn(NSString* jbAppsDir, NSString* trackingPlistPath,
                                       NSString* pkgClientSrcPath, JBContainerLookup lookupContainer,
                                       JBSignBinary signFn, RegisterBundle rebuild,
                                       JBIsInstalled isInstalled, NSString* jbroot) {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSDictionary* rawPrev = installDictionary(trackingPlistPath);
  if (!rawPrev && !absent(trackingPlistPath)) {
    NSLog(@"JB apps: cannot read ownership records, skipping synchronization");
    return;
  }
  NSDictionary* prevTracked = rawPrev ?: @{};
  NSMutableDictionary* persisted = [prevTracked mutableCopy];

  NSError* scanErr = nil;
  NSArray<NSString*>* items = [fm contentsOfDirectoryAtPath:jbAppsDir error:&scanErr];
  if (!items) {
    // Only treat jbAppsDir as empty when lstat confirms ENOENT. Any other enumeration error
    // (EACCES, EIO, EMFILE, transient mount state) aborts without removing tracked apps.
    if (!absent(jbAppsDir)) {
      NSLog(@"JB apps: cannot enumerate %@ (%@); preserving tracked apps", jbAppsDir,
            scanErr.localizedDescription);
      return;
    }
    items = @[];
  }
  if (!items.count && !prevTracked.count) return;

  NSMutableDictionary<NSString*, id>* tracked = [NSMutableDictionary dictionary];
  NSMutableSet<NSString*>* seenSourcePaths = [NSMutableSet set];

  for (NSString* item in [items sortedArrayUsingSelector:@selector(compare:)]) {
    if (!appName(item)) continue;
    @autoreleasepool {
      NSString* srcApp = [jbAppsDir stringByAppendingPathComponent:item];
      if (!realDirectory(srcApp)) continue;
      [seenSourcePaths addObject:srcApp];

      NSDictionary* info = installDictionary([srcApp stringByAppendingPathComponent:@"Info.plist"]);
      if (![info isKindOfClass:NSDictionary.class]) continue;
      NSString* bundleID = info[@"CFBundleIdentifier"];
      NSString* exe = info[@"CFBundleExecutable"];
      if (![bundleID isKindOfClass:NSString.class] || !bundleID.length ||
          ![exe isKindOfClass:NSString.class] || !exe.length ||
          ![exe isEqualToString:exe.lastPathComponent]) {
        continue;
      }

      void (^preservePrevious)(void) = ^(void) {
        if (prevTracked[bundleID]) tracked[bundleID] = prevTracked[bundleID];
      };

      struct stat srcSt;
      if (stat([srcApp stringByAppendingPathComponent:exe].fileSystemRepresentation, &srcSt) != 0 ||
          !S_ISREG(srcSt.st_mode)) {
        preservePrevious();
        continue;
      }

      const BOOL isSileo = [bundleID isEqualToString:@"org.coolstar.SileoStore"];
      NSMutableDictionary<NSString*, id>* srcCache = [NSMutableDictionary dictionary];
      srcCache[srcApp] = info;
      if (isSileo) {
        (void)installPkgClientBinaryAt([srcApp stringByAppendingPathComponent:@"giveMeRoot"],
                                       pkgClientSrcPath, signFn, srcCache);
      }

      NSError* err = nil;
      NSURL* bundle = lookupContainer ? lookupContainer(bundleID, &err) : nil;
      if (!bundle || !bundle.path.length || !realDirectory(bundle.path)) {
        NSLog(@"JB app %@: container lookup failed: %@", bundleID, err.localizedDescription);
        preservePrevious();
        continue;
      }

      NSString* backupDir = [bundle.path stringByAppendingPathComponent:@".jb-backup"];
      NSString* removeDir = [bundle.path stringByAppendingPathComponent:@".jb-remove-backup"];
      if (!recoverJBBackup(backupDir, bundleID, rebuild, isInstalled) ||
          !recoverJBBackup(removeDir, bundleID, rebuild, isInstalled)) {
        preservePrevious();
        continue;
      }
      NSData* fingerprint = jbFingerprint(srcApp);
      if (!fingerprint) {
        preservePrevious();
        continue;
      }
      NSDictionary* record = @{
        @"container" : bundle.path,
        @"source" : srcApp,
        @"app" : item,
        @"digest" : fingerprint,
      };

      NSString* dstApp = [bundle.path stringByAppendingPathComponent:item];
      struct stat dstSt;
      BOOL upToDate =
          realDirectory(dstApp) &&
          lstat([dstApp stringByAppendingPathComponent:exe].fileSystemRepresentation, &dstSt) == 0 &&
          S_ISREG(dstSt.st_mode) && [record isEqual:prevTracked[bundleID]];
      if (upToDate) {
        NSMutableDictionary<NSString*, id>* dstCache = [NSMutableDictionary dictionary];
        dstCache[dstApp] = info;
        BOOL clientOk = !isSileo ||
                        installPkgClientBinaryAt([dstApp stringByAppendingPathComponent:@"giveMeRoot"],
                                                 pkgClientSrcPath, signFn, dstCache);
        if (clientOk && isInstalled && isInstalled(bundleID, dstApp, info)) {
          tracked[bundleID] = record;
          continue;
        }
        if (clientOk && rebuild && rebuild(bundleID, dstApp, YES, info)) {
          tracked[bundleID] = record;
          continue;
        }
      }

      // Stage inside <container>/.jb-staging/<Name>.app so stagingApp keeps the ".app" extension
      // required by signBinary to attach main-app entitlements (team + keychain access group).
      NSString* stagingDir = [bundle.path stringByAppendingPathComponent:@".jb-staging"];
      NSString* stagingApp = [stagingDir stringByAppendingPathComponent:item];
      [fm removeItemAtPath:stagingDir error:nil];
      if (![fm createDirectoryAtPath:stagingDir withIntermediateDirectories:YES attributes:nil error:&err] ||
          ![fm copyItemAtPath:srcApp toPath:stagingApp error:&err]) {
        NSLog(@"JB app %@: staging copy failed: %@", bundleID, err.localizedDescription);
        [fm removeItemAtPath:stagingDir error:nil];
        preservePrevious();
        continue;
      }

      chmod(stagingApp.fileSystemRepresentation, 0755);
      NSMutableDictionary<NSString*, id>* infoCache = [NSMutableDictionary dictionary];
      infoCache[stagingApp] = info;
      unsigned signedCount = 0;
      BOOL signFailed = NO;
      for (NSString* rel in [[fm enumeratorAtPath:stagingApp] allObjects]) {
        @autoreleasepool {
          NSString* full = [stagingApp stringByAppendingPathComponent:rel];
          struct stat fst;
          if (lstat(full.fileSystemRepresentation, &fst) != 0 || S_ISLNK(fst.st_mode)) continue;
          chmod(full.fileSystemRepresentation, 0755);
          if (signFn) {
            enum AdhocSignResult sr = signFn(full, infoCache);
            if (sr == ADHOC_SIGN_SIGNED) {
              ++signedCount;
            } else if (sr == ADHOC_SIGN_ERROR) {
              NSLog(@"JB app %@: failed to ad-hoc sign %@", bundleID, rel);
              signFailed = YES;
              break;
            }
          }
        }
      }
      if (!signFailed && isSileo) {
        if (!installPkgClientBinaryAt([stagingApp stringByAppendingPathComponent:@"giveMeRoot"],
                                      pkgClientSrcPath, signFn, infoCache)) {
          NSLog(@"JB app %@: failed to stage giveMeRoot helper", bundleID);
          signFailed = YES;
        }
      }
      // After signing, which walks the copy: the new links lead out of it, into the jbroot.
      if (!signFailed && jbroot && !relinkJBRoot(stagingApp, jbroot)) {
        NSLog(@"JB app %@: cannot link the copy to its jbroot", bundleID);
        signFailed = YES;
      }
      if (signFailed) {
        [fm removeItemAtPath:stagingDir error:nil];
        preservePrevious();
        continue;
      }

      // Preserve existing .app bundle(s) in backupDir until rebuild confirms registration.
      NSArray<NSString*>* containerEntries = [fm contentsOfDirectoryAtPath:bundle.path error:nil];
      if (!containerEntries) {
        [fm removeItemAtPath:stagingDir error:nil];
        preservePrevious();
        continue;
      }
      NSMutableArray<NSString*>* backedUp = [NSMutableArray array];
      BOOL backupOk = YES;
      for (NSString* old in containerEntries) {
        if (!appName(old)) continue;
        // A package appearing after an IPA must not take over its container.
        if (!prevTracked[bundleID]) {
          NSLog(@"JB app %@: leaving an existing unmanaged application in place", bundleID);
          backupOk = NO;
          break;
        }
        if (!backedUp.count &&
            ![fm createDirectoryAtPath:backupDir withIntermediateDirectories:YES attributes:nil error:&err]) {
          backupOk = NO;
          break;
        }
        if (!moveAside([bundle.path stringByAppendingPathComponent:old],
                       [backupDir stringByAppendingPathComponent:old])) {
          backupOk = NO;
          break;
        }
        [backedUp addObject:old];
      }

      // First installs have no backup. Record ownership before publication so
      // a restart during registration cannot mistake the new app for an IPA.
      // Keep every other owner's last durable record until reconciliation ends.
      if (backupOk && !prevTracked[bundleID]) {
        persisted[bundleID] = record;
        if (!saveJBOwners(trackingPlistPath, persisted)) {
          [persisted removeObjectForKey:bundleID];
          [fm removeItemAtPath:stagingDir error:nil];
          NSLog(@"JB app %@: cannot record ownership, leaving container unchanged", bundleID);
          continue;
        }
      }
      BOOL swapOk = backupOk && moveAside(stagingApp, dstApp);
      [fm removeItemAtPath:stagingDir error:nil];
      BOOL registered = swapOk && (!rebuild || rebuild(bundleID, dstApp, YES, info));
      if (!registered) {
        NSLog(@"JB app %@: swap/registration failed (swap=%d); rolling back", bundleID, swapOk);
        if (swapOk) [fm removeItemAtPath:dstApp error:nil];
        NSString* restoredOld = nil;
        for (NSString* old in backedUp) {
          NSString* target = [bundle.path stringByAppendingPathComponent:old];
          if (moveAside([backupDir stringByAppendingPathComponent:old], target)) {
            restoredOld = target;
          }
        }
        (void)rmdir(backupDir.fileSystemRepresentation);  // only if fully restored
        if (restoredOld && rebuild) {
          NSDictionary* oldInfo =
              installDictionary([restoredOld stringByAppendingPathComponent:@"Info.plist"]);
          (void)rebuild(bundleID, restoredOld, oldInfo != nil, oldInfo);
        }
        preservePrevious();
        continue;
      }

      [fm removeItemAtPath:backupDir error:nil];
      tracked[bundleID] = record;
      if (signedCount > 0) NSLog(@"JB app %@: ad-hoc signed %u Mach-O file(s)", bundleID, signedCount);
      NSLog(@"JB app %@ registered from %@", bundleID, srcApp);
    }
  }

  // Reconcile removals: only remove a previously tracked bundle when lstat on its recorded
  // /private/var/jb/Applications/<App>.app confirms ENOENT, and keep a backup until
  // LaunchServices rebuild confirms unregistration.
  for (NSString* oldID in prevTracked) {
    if (tracked[oldID]) continue;
    NSString *oldContainer = nil, *oldSource = nil, *oldApp = nil;
    extractTrackedJBEntry(prevTracked[oldID], jbAppsDir, &oldContainer, &oldSource, &oldApp);
    if (!oldContainer.length) continue;

    if (oldSource.length) {
      if ([seenSourcePaths containsObject:oldSource] || !absent(oldSource)) {
        tracked[oldID] = prevTracked[oldID];
        continue;
      }
    } else if (!absent(jbAppsDir)) {
      // Legacy string record without a recorded source path: verify inside oldContainer which
      // .app leaf was installed and check <jbAppsDir>/<leaf> via lstat before removing.
      NSArray<NSString*>* existing = [fm contentsOfDirectoryAtPath:oldContainer error:nil];
      if (!existing) {
        tracked[oldID] = prevTracked[oldID];
        continue;
      }
      BOOL sourceStillPresent = NO;
      for (NSString* entry in existing) {
        if (appName(entry) && !absent([jbAppsDir stringByAppendingPathComponent:entry])) {
          sourceStillPresent = YES;
          break;
        }
      }
      if (sourceStillPresent) {
        tracked[oldID] = prevTracked[oldID];
        continue;
      }
    }

    if (!realDirectory(oldContainer)) continue;
    NSString* rmBackup = [oldContainer stringByAppendingPathComponent:@".jb-remove-backup"];
    if (!recoverJBBackup([oldContainer stringByAppendingPathComponent:@".jb-backup"], oldID, rebuild, isInstalled) ||
        !recoverJBBackup(rmBackup, oldID, rebuild, isInstalled)) {
      tracked[oldID] = prevTracked[oldID];
      continue;
    }
    NSArray<NSString*>* entries = [fm contentsOfDirectoryAtPath:oldContainer error:nil];
    if (!entries) {
      tracked[oldID] = prevTracked[oldID];
      continue;
    }
    NSMutableArray<NSString*>* movedOut = [NSMutableArray array];
    BOOL moveOk = YES;
    for (NSString* entry in entries) {
      if (!appName(entry)) continue;
      if (!movedOut.count &&
          ![fm createDirectoryAtPath:rmBackup withIntermediateDirectories:YES attributes:nil error:nil]) {
        moveOk = NO;
        break;
      }
      if (!moveAside([oldContainer stringByAppendingPathComponent:entry],
                     [rmBackup stringByAppendingPathComponent:entry])) {
        moveOk = NO;
        break;
      }
      [movedOut addObject:entry];
    }
    if (!movedOut.count && moveOk) continue;  // already gone

    BOOL unregOk = moveOk && (!rebuild || rebuild(oldID, nil, NO, nil));
    if (!unregOk) {
      NSString* restored = nil;
      for (NSString* entry in movedOut) {
        NSString* dst = [oldContainer stringByAppendingPathComponent:entry];
        if (moveAside([rmBackup stringByAppendingPathComponent:entry], dst)) restored = dst;
      }
      (void)rmdir(rmBackup.fileSystemRepresentation);
      if (restored && rebuild) {
        NSDictionary* oldInfo =
            installDictionary([restored stringByAppendingPathComponent:@"Info.plist"]);
        (void)rebuild(oldID, restored, oldInfo != nil, oldInfo);
      }
      tracked[oldID] = prevTracked[oldID];
      continue;
    }
    [fm removeItemAtPath:rmBackup error:nil];
    NSLog(@"JB app %@ unregistered and removed from %@", oldID, oldContainer);
  }

  if (![tracked isEqualToDictionary:persisted] && !saveJBOwners(trackingPlistPath, tracked))
    NSLog(@"JB apps: cannot save reconciled ownership records");
}

#endif  // IDROID_JB_SYNC_H
