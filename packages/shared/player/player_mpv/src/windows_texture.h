#pragma once

#include <flutter_texture_registrar.h>

#include <memory>
#include <mutex>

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

}  // namespace guidecast
