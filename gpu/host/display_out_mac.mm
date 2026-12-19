// SPDX-License-Identifier: GPL-3.0-or-later

// The Mac's display out (display_out.hpp): a CAMetalLayer in a Core Animation context of this
// process's, which the library draws the guest's presents into (rvg_macos_set_metal_layer) and
// the Mac app shows in its window by the context's ID (a CALayerHost). CAContext is QuartzCore's
// private class for a layer tree another process shows; its interface here is only what is used.
//
// The link is a Unix stream socket this process listens on, one app at a time, 16-byte packets:
//   to the app:   'IDCX' context ID, width, height   (at connect, and when the size changes)
//                 'IDLV' live (1: the layer shows the guest's picture; 0: the app shows its own)
//                 'IDFR' pictures drawn, in so many milliseconds (about once a second, while they come)
//   from the app: 'IDSH' showing (1: its window is on screen)
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

#include <errno.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <atomic>
#include <mutex>
#include <thread>

#include "display_out.hpp"

typedef uint32_t CGSConnectionID;
extern "C" CGSConnectionID CGSMainConnectionID(void);

@interface CAContext : NSObject
+ (instancetype)contextWithCGSConnection:(CGSConnectionID)connection options:(NSDictionary*)options;
@property(readonly) uint32_t contextId;
@property(strong) CALayer* layer;
@end

namespace {
constexpr uint32_t kContext = 0x49444358;  // 'IDCX'
constexpr uint32_t kLive = 0x49444c56;     // 'IDLV'
constexpr uint32_t kShowing = 0x49445348;  // 'IDSH'
constexpr uint32_t kRate = 0x49444652;     // 'IDFR'

bool send_packet(int fd, uint32_t a, uint32_t b, uint32_t c, uint32_t d) {
  const uint32_t words[4] = {a, b, c, d};
  return fd >= 0 && send(fd, words, sizeof words, 0) == static_cast<ssize_t>(sizeof words);
}
}  // namespace

struct DisplayOut::Impl {
  void (*say)(const char* fmt, ...) = nullptr;
  CAContext* context = nil;
  CAMetalLayer* layer = nil;
  int listener = -1;
  std::mutex lock;
  int app = -1;  // lock held
  std::atomic<bool> showing{false};
  bool live = false;  // lock held
  uint32_t drawn = 0;  // pictures since `drawn_since` (the present lock's, gpu-host.cpp)
  CFTimeInterval drawn_since = 0;

  void serve() {
    for (;;) {
      const int fd = accept(listener, nullptr, nullptr);
      if (fd < 0) {
        if (errno == EINTR) continue;
        say("the display: accept: %s", strerror(errno));
        return;
      }
      int on = 1;
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
      {
        std::lock_guard<std::mutex> hold(lock);
        if (app >= 0) close(app);
        app = fd;
        send_packet(fd, kContext, context.contextId, static_cast<uint32_t>(layer.drawableSize.width),
                    static_cast<uint32_t>(layer.drawableSize.height));
        send_packet(fd, kLive, live, 0, 0);
      }
      say("the display: the app connected (context %u)", context.contextId);
      uint32_t words[4];
      for (;;) {
        size_t got = 0;
        while (got < sizeof words) {
          const ssize_t n = recv(fd, reinterpret_cast<char*>(words) + got, sizeof words - got, 0);
          if (n <= 0) break;
          got += static_cast<size_t>(n);
        }
        if (got < sizeof words) break;
        if (words[0] == kShowing) {
          const bool now = words[1] != 0;
          if (showing.exchange(now) != now) say("the display: the app %s", now ? "shows it" : "hides it");
        }
      }
      std::lock_guard<std::mutex> hold(lock);
      if (app == fd) {
        app = -1;
        showing.store(false);
        say("the display: the app is gone");
      }
      close(fd);
    }
  }
};

namespace {

// reims-vgpu's Metal presenter configures and resizes the host's CAMetalLayer from worker
// threads with no CFRunLoop (rvg_macos_set_metal_layer on the hello thread and
// MetalPresenter::draw on reims-vgpu.window, calling setDrawableSize: on every frame).
// Leaving uncommitted implicit CATransactions on runloop-less threads emits QuartzCore
// warnings and can stall CAMetalLayer's CAImageQueue drawable return across processes.
// Configure the layer up front in a flushed CATransaction (with displaySyncEnabled = NO,
// since guest swaps are already paced and WindowServer composites CALayerHost on vsync),
// skip redundant no-op setter calls on this layer, and flush real changes immediately.
std::atomic<const void*> g_display_layer{nullptr};
std::atomic<void (*)(const char*, ...)> g_display_say{nullptr};
std::atomic<uint64_t> g_next_drawable_nils{0};

using SetSizeFn = void (*)(id, SEL, CGSize);
using SetObjFn = void (*)(id, SEL, id);
using SetFmtFn = void (*)(id, SEL, MTLPixelFormat);
using SetBoolFn = void (*)(id, SEL, BOOL);
using SetCSFn = void (*)(id, SEL, CGColorSpaceRef);
using SetColorFn = void (*)(id, SEL, CGColorRef);
using NextDrawableFn = id (*)(id, SEL);

SetSizeFn g_orig_set_drawable_size = nullptr;
SetObjFn g_orig_set_device = nullptr;
SetFmtFn g_orig_set_pixel_format = nullptr;
SetBoolFn g_orig_set_fb_only = nullptr;
SetCSFn g_orig_set_colorspace = nullptr;
SetColorFn g_orig_set_bg_color = nullptr;
SetBoolFn g_orig_set_opaque = nullptr;
NextDrawableFn g_orig_next_drawable = nullptr;

inline bool is_display_layer(id self) {
  return (__bridge const void*)self == g_display_layer.load(std::memory_order_acquire);
}

void safe_set_drawable_size(id self, SEL _cmd, CGSize size) {
  if (!is_display_layer(self)) {
    g_orig_set_drawable_size(self, _cmd, size);
    return;
  }
  const CGSize cur = ((CAMetalLayer*)self).drawableSize;
  if (cur.width == size.width && cur.height == size.height) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_drawable_size(self, _cmd, size);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_device(id self, SEL _cmd, id device) {
  if (!is_display_layer(self)) {
    g_orig_set_device(self, _cmd, device);
    return;
  }
  if (((CAMetalLayer*)self).device == device) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_device(self, _cmd, device);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_pixel_format(id self, SEL _cmd, MTLPixelFormat fmt) {
  if (!is_display_layer(self)) {
    g_orig_set_pixel_format(self, _cmd, fmt);
    return;
  }
  if (((CAMetalLayer*)self).pixelFormat == fmt) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_pixel_format(self, _cmd, fmt);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_fb_only(id self, SEL _cmd, BOOL fb_only) {
  if (!is_display_layer(self)) {
    g_orig_set_fb_only(self, _cmd, fb_only);
    return;
  }
  if (((CAMetalLayer*)self).framebufferOnly == fb_only) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_fb_only(self, _cmd, fb_only);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_colorspace(id self, SEL _cmd, CGColorSpaceRef cs) {
  if (!is_display_layer(self)) {
    g_orig_set_colorspace(self, _cmd, cs);
    return;
  }
  CGColorSpaceRef cur = ((CAMetalLayer*)self).colorspace;
  if (cur == cs || (cur && cs && CFEqual(cur, cs))) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_colorspace(self, _cmd, cs);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_bg_color(id self, SEL _cmd, CGColorRef bg) {
  if (!is_display_layer(self)) {
    g_orig_set_bg_color(self, _cmd, bg);
    return;
  }
  CGColorRef cur = ((CALayer*)self).backgroundColor;
  if (cur == bg || (cur && bg && CGColorEqualToColor(cur, bg))) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_bg_color(self, _cmd, bg);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_opaque(id self, SEL _cmd, BOOL opaque) {
  if (!is_display_layer(self)) {
    g_orig_set_opaque(self, _cmd, opaque);
    return;
  }
  if (((CALayer*)self).opaque == opaque) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_opaque(self, _cmd, opaque);
    [CATransaction commit];
    [CATransaction flush];
  }
}

id safe_next_drawable(id self, SEL _cmd) {
  id drawable = g_orig_next_drawable(self, _cmd);
  if (!drawable && is_display_layer(self)) {
    const uint64_t n = ++g_next_drawable_nils;
    if (n <= 5 || n % 32 == 0) {
      if (auto say = g_display_say.load(std::memory_order_acquire)) {
        CAMetalLayer* l = (CAMetalLayer*)self;
        say("the display: nextDrawable returned nil (%llu so far, %.0fx%.0f, sync=%d)",
            (unsigned long long)n, l.drawableSize.width, l.drawableSize.height,
            (int)l.displaySyncEnabled);
      }
    }
  }
  return drawable;
}

void install_metal_layer_guards(CAMetalLayer* layer, void (*say)(const char* fmt, ...)) {
  g_display_say.store(say, std::memory_order_release);
  g_display_layer.store((__bridge const void*)layer, std::memory_order_release);
  static std::once_flag once;
  std::call_once(once, [] {
    Class cls = [CAMetalLayer class];
    if (Method m = class_getInstanceMethod(cls, @selector(setDrawableSize:)))
      g_orig_set_drawable_size = reinterpret_cast<SetSizeFn>(
          method_setImplementation(m, reinterpret_cast<IMP>(safe_set_drawable_size)));
    if (Method m = class_getInstanceMethod(cls, @selector(setDevice:)))
      g_orig_set_device = reinterpret_cast<SetObjFn>(
          method_setImplementation(m, reinterpret_cast<IMP>(safe_set_device)));
    if (Method m = class_getInstanceMethod(cls, @selector(setPixelFormat:)))
      g_orig_set_pixel_format = reinterpret_cast<SetFmtFn>(
          method_setImplementation(m, reinterpret_cast<IMP>(safe_set_pixel_format)));
    if (Method m = class_getInstanceMethod(cls, @selector(setFramebufferOnly:)))
      g_orig_set_fb_only = reinterpret_cast<SetBoolFn>(
          method_setImplementation(m, reinterpret_cast<IMP>(safe_set_fb_only)));
    if (Method m = class_getInstanceMethod(cls, @selector(setColorspace:)))
      g_orig_set_colorspace = reinterpret_cast<SetCSFn>(
          method_setImplementation(m, reinterpret_cast<IMP>(safe_set_colorspace)));
    if (Method m = class_getInstanceMethod(cls, @selector(setBackgroundColor:)))
      g_orig_set_bg_color = reinterpret_cast<SetColorFn>(
          method_setImplementation(m, reinterpret_cast<IMP>(safe_set_bg_color)));
    if (Method m = class_getInstanceMethod(cls, @selector(setOpaque:)))
      g_orig_set_opaque = reinterpret_cast<SetBoolFn>(
          method_setImplementation(m, reinterpret_cast<IMP>(safe_set_opaque)));
    if (Method m = class_getInstanceMethod(cls, @selector(nextDrawable)))
      g_orig_next_drawable = reinterpret_cast<NextDrawableFn>(
          method_setImplementation(m, reinterpret_cast<IMP>(safe_next_drawable)));
  });
}

}  // namespace

DisplayOut::DisplayOut(void (*say)(const char* fmt, ...)) : impl_(new Impl) { impl_->say = say; }

DisplayOut::~DisplayOut() = default;

bool DisplayOut::start(uint32_t width, uint32_t height, const std::string& socket_path) {
  Impl& d = *impl_;
  @autoreleasepool {
    d.context = [CAContext contextWithCGSConnection:CGSMainConnectionID() options:@{}];
    if (!d.context) {
      d.say("the display: no Core Animation context");
      return false;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    d.layer = [CAMetalLayer layer];
    d.layer.anchorPoint = CGPointZero;
    d.layer.bounds = CGRectMake(0, 0, width, height);
    d.layer.contentsScale = 1;
    d.layer.drawableSize = CGSizeMake(width, height);
    d.layer.device = MTLCreateSystemDefaultDevice();
    d.layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    if (CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB)) {
      d.layer.colorspace = srgb;
      CGColorSpaceRelease(srgb);
    }
    d.layer.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
    d.layer.opaque = YES;
    d.layer.framebufferOnly = NO;
    d.layer.displaySyncEnabled = NO;
    d.context.layer = d.layer;
    [CATransaction commit];
    [CATransaction flush];
    install_metal_layer_guards(d.layer, d.say);
  }
  sockaddr_un addr = {};
  addr.sun_family = AF_UNIX;
  if (socket_path.size() >= sizeof addr.sun_path) return false;
  memcpy(addr.sun_path, socket_path.c_str(), socket_path.size() + 1);
  unlink(addr.sun_path);
  d.listener = socket(AF_UNIX, SOCK_STREAM, 0);
  if (d.listener < 0 || bind(d.listener, reinterpret_cast<sockaddr*>(&addr), sizeof addr) != 0 ||
      listen(d.listener, 2) != 0) {
    d.say("the display: cannot listen on %s: %s", addr.sun_path, strerror(errno));
    return false;
  }
  width_ = width;
  height_ = height;
  std::thread([&d] { d.serve(); }).detach();
  d.say("the display: context %u, %ux%u, app link %s", d.context.contextId, width, height, addr.sun_path);
  return true;
}

void* DisplayOut::window() const { return (__bridge void*)impl_->layer; }

bool DisplayOut::showing() { return impl_->showing.load(); }

// Live is told by the copy notice (set_live); this counts the pictures, for the app's status.
void DisplayOut::note_presented() {
  Impl& d = *impl_;
  const CFTimeInterval now = CACurrentMediaTime();
  if (now - d.drawn_since > 2) d.drawn = 0, d.drawn_since = now;  // after a still screen
  ++d.drawn;
  if (now - d.drawn_since < 1) return;
  const auto ms = static_cast<uint32_t>((now - d.drawn_since) * 1000);
  {
    std::lock_guard<std::mutex> hold(d.lock);
    send_packet(d.app, kRate, d.drawn, ms, 0);
  }
  d.drawn = 0, d.drawn_since = now;
}

void DisplayOut::resize(uint32_t width, uint32_t height) {
  Impl& d = *impl_;
  if (!width || !height || (width == width_ && height == height_)) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    d.layer.bounds = CGRectMake(0, 0, width, height);
    d.layer.drawableSize = CGSizeMake(width, height);
    [CATransaction commit];
    [CATransaction flush];
  }
  width_ = width;
  height_ = height;
  d.say("the display: %ux%u now", width, height);
  std::lock_guard<std::mutex> hold(d.lock);
  send_packet(d.app, kContext, d.context.contextId, width, height);
  send_packet(d.app, kLive, d.live, 0, 0);
}

void DisplayOut::set_live(bool live) {
  Impl& d = *impl_;
  std::lock_guard<std::mutex> hold(d.lock);
  if (d.live == live) return;
  d.live = live;
  send_packet(d.app, kLive, live, 0, 0);
  d.say("the display: %s", live ? "live" : "fallback");
}

// MTLHeapDescriptor's setPinnedGPUAddress: (v@:Q, the method reims-vgpu's Metal platform pins a
// context's heaps with) on a small shared placement heap, as that platform makes them.
int metal_pins_gpu_address(uint64_t address) {
  @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    MTLHeapDescriptor* heap = [MTLHeapDescriptor new];
    SEL pin = NSSelectorFromString(@"setPinnedGPUAddress:");
    if (!device || ![heap respondsToSelector:pin]) return -1;
    heap.size = 0x20000;
    heap.type = MTLHeapTypePlacement;
    heap.storageMode = MTLStorageModeShared;
    ((void (*)(id, SEL, uint64_t))objc_msgSend)(heap, pin, address);
    return [device newHeapWithDescriptor:heap] != nil ? 1 : 0;
  }
}
