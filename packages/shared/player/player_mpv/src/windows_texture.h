#pragma once

#include <flutter_texture_registrar.h>

#include <future>
#include <memory>
#include <mutex>
#include <utility>

#ifdef _WIN32
#include <d3d11.h>
#endif

namespace guidecast {

// One registration per tune. The producer offers completed, immutable frames.
// Retain only the latest frame and any frame Flutter is currently opening.
// Keep this object alive until asynchronous texture unregistration completes.
class WindowsTexture {
 public:
  FlutterDesktopTextureInfo Info() {
    FlutterDesktopTextureInfo info{};
    info.type = kFlutterDesktopGpuSurfaceTexture;
    info.gpu_surface_config = {sizeof(FlutterDesktopGpuSurfaceTextureConfig),
                               kFlutterDesktopGpuSurfaceTypeD3d11Texture2D,
                               Acquire, this};
    return info;
  }

  // Stop accepting frames before unregistering. A raster callback that already
  // acquired the old picture must be able to finish opening its texture.
  void Stop() {
    std::shared_ptr<void> previous;
    {
      std::lock_guard<std::mutex> guard(lock_);
      stopped_ = true;
      previous.swap(latest_);
    }
  }

 protected:
  WindowsTexture() = default;
  ~WindowsTexture() = default;

  bool PublishBgra(std::shared_ptr<void> texture, size_t width, size_t height) {
    if (!texture || !width || !height) return false;
    std::lock_guard<std::mutex> guard(lock_);
    if (stopped_) return false;
    // Drop the previous reference outside the lock.
    latest_.swap(texture);
    width_ = width;
    height_ = height;
    return true;
  }

 private:
  static const FlutterDesktopGpuSurfaceDescriptor* Acquire(size_t, size_t,
                                                           void* data) {
    auto& self = *static_cast<WindowsTexture*>(data);
    std::lock_guard<std::mutex> guard(self.lock_);
    // Flutter's Windows raster thread opens one surface at a time. Refuse
    // re-entry rather than mutate a descriptor while its handle is on loan.
    if (!self.latest_ || self.opening_) return nullptr;
    self.opening_ = self.latest_;
    self.descriptor_ = {sizeof(FlutterDesktopGpuSurfaceDescriptor),
                        self.opening_.get(), self.width_, self.height_,
                        self.width_, self.height_,
                        kFlutterDesktopPixelFormatBGRA8888, Release, data};
    return &self.descriptor_;
  }

  static void Release(void* data) {
    auto& self = *static_cast<WindowsTexture*>(data);
    std::shared_ptr<void> opened;
    {
      std::lock_guard<std::mutex> guard(self.lock_);
      opened.swap(self.opening_);
    }
    // Flutter 3.50.3 still reads visible_width and visible_height after
    // release_callback. Only the next raster callback changes descriptor_.
  }

  std::mutex lock_;
  bool stopped_ = false;
  std::shared_ptr<void> latest_;
  size_t width_ = 0;
  size_t height_ = 0;
  std::shared_ptr<void> opening_;
  FlutterDesktopGpuSurfaceDescriptor descriptor_{};
};

#ifdef _WIN32
class D3d11Texture final : public WindowsTexture {
 public:
  // The producer is responsible for interop with Flutter's graphics device
  // and for synchronizing the completed draw before publishing a surface.
  bool Publish(ID3D11Texture2D* texture) {
    if (!texture) return false;
    D3D11_TEXTURE2D_DESC desc{};
    texture->GetDesc(&desc);
    if (desc.Format != DXGI_FORMAT_B8G8R8A8_UNORM || desc.ArraySize != 1 ||
        desc.MipLevels != 1 || desc.SampleDesc.Count != 1 ||
        desc.Usage != D3D11_USAGE_DEFAULT ||
        !(desc.BindFlags & D3D11_BIND_SHADER_RESOURCE) ||
        !(desc.BindFlags & D3D11_BIND_RENDER_TARGET)) {
      return false;
    }
    texture->AddRef();
    auto held = std::shared_ptr<void>(texture, [](ID3D11Texture2D* t) {
      t->Release();
    });
    return PublishBgra(held, desc.Width, desc.Height);
  }
};
#endif

// Use Flutter's C ABI directly. The standalone contract test supplies the
// same three function signatures without loading a Flutter engine.
struct WindowsTextureApi {
  decltype(&FlutterDesktopTextureRegistrarRegisterExternalTexture) attach =
      FlutterDesktopTextureRegistrarRegisterExternalTexture;
  decltype(&FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable)
      mark = FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable;
  decltype(&FlutterDesktopTextureRegistrarUnregisterExternalTexture) detach =
      FlutterDesktopTextureRegistrarUnregisterExternalTexture;
};

enum class TextureRegistration { kMissingRegistrar, kRejected, kRegistered };
enum class TexturePublication { kStopped, kInvalidFrame, kMarkFailed, kMarked };

// A tune owns one registration across preview, resize and full screen.
// The engine owns the registrar. Keep it running until Unregistered() is
// ready. Never wait on the platform or raster thread that services Flutter.
template <class Texture>
class WindowsTextureRegistration final {
 public:
  explicit WindowsTextureRegistration(FlutterDesktopTextureRegistrarRef ref,
                                      WindowsTextureApi api = {}) {
    if (!ref || !api.attach || !api.mark || !api.detach) return;
    auto binding = std::make_shared<Binding>(ref, api);
    const auto info = binding->entry->texture.Info();
    const auto id = api.attach(ref, &info);
    // FlutterWindowsTextureRegistrar returns a positive ID or -1.
    if (id <= 0) {
      status_ = TextureRegistration::kRejected;
      return;
    }
    binding->id = id;
    unregistered_ = binding->entry->completion->done.get_future().share();
    id_ = id;
    status_ = TextureRegistration::kRegistered;
    active_ = std::move(binding);
  }

  WindowsTextureRegistration(const WindowsTextureRegistration&) = delete;
  WindowsTextureRegistration& operator=(const WindowsTextureRegistration&) =
      delete;
  ~WindowsTextureRegistration() { Stop(); }

  TextureRegistration Status() const { return status_; }
  int64_t Id() const { return id_; }
  // Only successful registrations have a completion to observe.
  std::shared_future<void> Unregistered() const { return unregistered_; }

  template <class... Args>
  TexturePublication Publish(Args&&... args) {
    // Pin the registration through the whole notification. Stop can run
    // concurrently, even from inside mark, without unregistering under it.
    auto binding = std::atomic_load(&active_);
    if (!binding) return TexturePublication::kStopped;
    const bool published =
        binding->entry->texture.Publish(std::forward<Args>(args)...);
    if (!std::atomic_load(&active_)) return TexturePublication::kStopped;
    if (!published) return TexturePublication::kInvalidFrame;
    if (!binding->api.mark(binding->ref, binding->id)) {
      Stop();
      return TexturePublication::kMarkFailed;
    }
    // Acceptance schedules work. It does not establish frame consumption.
    return TexturePublication::kMarked;
  }

  void Stop() {
    auto binding = std::atomic_exchange(&active_, std::shared_ptr<Binding>{});
    if (binding) binding->entry->texture.Stop();
  }

 private:
  struct Completion {
    std::promise<void> done;
    ~Completion() { done.set_value(); }
  };

  struct Entry {
    // Destruction releases the texture before signalling completion.
    std::shared_ptr<Completion> completion = std::make_shared<Completion>();
    Texture texture;
  };

  struct Binding {
    Binding(FlutterDesktopTextureRegistrarRef ref, WindowsTextureApi api)
        : ref(ref), api(api) {}

    ~Binding() {
      if (id <= 0) return;
      // Pin completion until BOTH the callback releases the texture and
      // detach returns. Flutter can invoke the callback inline.
      auto completion = entry->completion;
      api.detach(ref, id, [](void* data) { delete static_cast<Entry*>(data); },
                 entry.release());
    }

    FlutterDesktopTextureRegistrarRef ref;
    WindowsTextureApi api;
    int64_t id = -1;
    std::unique_ptr<Entry> entry = std::make_unique<Entry>();
  };

  TextureRegistration status_ = TextureRegistration::kMissingRegistrar;
  int64_t id_ = -1;
  std::shared_future<void> unregistered_;
  std::shared_ptr<Binding> active_;
};

#ifdef _WIN32
using RegisteredD3d11Texture = WindowsTextureRegistration<D3d11Texture>;
#endif

}  // namespace guidecast
