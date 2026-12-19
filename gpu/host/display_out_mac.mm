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
#include <time.h>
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
  CFTimeInterval live_said = 0;  // lock held: when a change of `live` was last logged
  uint32_t live_unsaid = 0;      // lock held: the changes since that were not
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
// Configure the layer up front in a flushed CATransaction, skip redundant no-op setter calls
// on this layer, and flush real changes immediately.
//
// Only CAMetalLayer's own methods are replaced, and only those the presenter calls or that
// belong to the drawables (CALayer's setBackgroundColor: and setOpaque: are every layer's in
// the process, and nothing sets them after start()). Each original is stored before its
// replacement can be called, and read atomically.
std::atomic<const void*> g_display_layer{nullptr};
std::atomic<void (*)(const char*, ...)> g_display_say{nullptr};
std::atomic<uint64_t> g_next_drawable_nils{0};
std::atomic<uint64_t> g_next_drawable_said_ns{0};  // when a nil was last logged

using SetSizeFn = void (*)(id, SEL, CGSize);
using SetObjFn = void (*)(id, SEL, id);
using SetFmtFn = void (*)(id, SEL, MTLPixelFormat);
using SetBoolFn = void (*)(id, SEL, BOOL);
using SetCSFn = void (*)(id, SEL, CGColorSpaceRef);
using NextDrawableFn = id (*)(id, SEL);

std::atomic<SetSizeFn> g_orig_set_drawable_size{nullptr};
std::atomic<SetObjFn> g_orig_set_device{nullptr};
std::atomic<SetFmtFn> g_orig_set_pixel_format{nullptr};
std::atomic<SetBoolFn> g_orig_set_fb_only{nullptr};
std::atomic<SetCSFn> g_orig_set_colorspace{nullptr};
std::atomic<NextDrawableFn> g_orig_next_drawable{nullptr};

inline bool is_display_layer(id self) {
  return (__bridge const void*)self == g_display_layer.load(std::memory_order_acquire);
}

void safe_set_drawable_size(id self, SEL _cmd, CGSize size) {
  if (!is_display_layer(self)) {
    g_orig_set_drawable_size.load()(self, _cmd, size);
    return;
  }
  const CGSize cur = ((CAMetalLayer*)self).drawableSize;
  if (cur.width == size.width && cur.height == size.height) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_drawable_size.load()(self, _cmd, size);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_device(id self, SEL _cmd, id device) {
  if (!is_display_layer(self)) {
    g_orig_set_device.load()(self, _cmd, device);
    return;
  }
  if (((CAMetalLayer*)self).device == device) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_device.load()(self, _cmd, device);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_pixel_format(id self, SEL _cmd, MTLPixelFormat fmt) {
  if (!is_display_layer(self)) {
    g_orig_set_pixel_format.load()(self, _cmd, fmt);
    return;
  }
  if (((CAMetalLayer*)self).pixelFormat == fmt) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_pixel_format.load()(self, _cmd, fmt);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_fb_only(id self, SEL _cmd, BOOL fb_only) {
  if (!is_display_layer(self)) {
    g_orig_set_fb_only.load()(self, _cmd, fb_only);
    return;
  }
  if (((CAMetalLayer*)self).framebufferOnly == fb_only) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_fb_only.load()(self, _cmd, fb_only);
    [CATransaction commit];
    [CATransaction flush];
  }
}

void safe_set_colorspace(id self, SEL _cmd, CGColorSpaceRef cs) {
  if (!is_display_layer(self)) {
    g_orig_set_colorspace.load()(self, _cmd, cs);
    return;
  }
  CGColorSpaceRef cur = ((CAMetalLayer*)self).colorspace;
  if (cur == cs || (cur && cs && CFEqual(cur, cs))) return;
  @autoreleasepool {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    g_orig_set_colorspace.load()(self, _cmd, cs);
    [CATransaction commit];
    [CATransaction flush];
  }
}

id safe_next_drawable(id self, SEL _cmd) {
  id drawable = g_orig_next_drawable.load()(self, _cmd);
  if (!drawable && is_display_layer(self)) {
    // The first few, then one line in five seconds at most: a stalled presenter asks again
    // and again.
    const uint64_t n = ++g_next_drawable_nils;
    const uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    uint64_t said = g_next_drawable_said_ns.load();
    if ((n <= 5 || now - said >= 5000000000ull) && g_next_drawable_said_ns.compare_exchange_strong(said, now)) {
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

// Replaces CAMetalLayer's own `sel` with `mine`, the original into `orig` first. A method the
// class only inherits is left alone: replacing it would replace its superclass's.
template <typename Fn>
void guard_method(Class cls, SEL sel, std::atomic<Fn>& orig, Fn mine) {
  Method m = class_getInstanceMethod(cls, sel);
  if (!m || m == class_getInstanceMethod(class_getSuperclass(cls), sel)) return;
  orig.store(reinterpret_cast<Fn>(method_getImplementation(m)));
  orig.store(reinterpret_cast<Fn>(method_setImplementation(m, reinterpret_cast<IMP>(mine))));
}

void install_metal_layer_guards(CAMetalLayer* layer, void (*say)(const char* fmt, ...)) {
  g_display_say.store(say, std::memory_order_release);
  g_display_layer.store((__bridge const void*)layer, std::memory_order_release);
  static std::once_flag once;
  std::call_once(once, [] {
    Class cls = [CAMetalLayer class];
    guard_method(cls, @selector(setDrawableSize:), g_orig_set_drawable_size, &safe_set_drawable_size);
    guard_method(cls, @selector(setDevice:), g_orig_set_device, &safe_set_device);
    guard_method(cls, @selector(setPixelFormat:), g_orig_set_pixel_format, &safe_set_pixel_format);
    guard_method(cls, @selector(setFramebufferOnly:), g_orig_set_fb_only, &safe_set_fb_only);
    guard_method(cls, @selector(setColorspace:), g_orig_set_colorspace, &safe_set_colorspace);
    guard_method(cls, @selector(nextDrawable), g_orig_next_drawable, &safe_next_drawable);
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
    // No color space is set, as before: with one, every Mac would show iOS's colors differently.
    d.layer.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
    d.layer.opaque = YES;
    d.layer.framebufferOnly = NO;
    // displaySyncEnabled stays the layer's default (on), as before: off changes every Mac's frame pacing.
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
  // A line a second at most, with the count of the changes that got none.
  const CFTimeInterval now = CACurrentMediaTime();
  if (now - d.live_said < 1) {
    ++d.live_unsaid;
    return;
  }
  if (d.live_unsaid)
    d.say("the display: %s (%u changes before it not logged)", live ? "live" : "fallback", d.live_unsaid);
  else
    d.say("the display: %s", live ? "live" : "fallback");
  d.live_said = now;
  d.live_unsaid = 0;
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
