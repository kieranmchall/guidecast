#include "../src/windows_texture.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <initializer_list>
#include <thread>

#ifdef _WIN32
#include <wrl/client.h>
#endif

namespace {
void Check(bool condition, int line) {
  if (!condition) {
    std::fprintf(stderr, "Windows texture contract failed at line %d\n", line);
    std::exit(EXIT_FAILURE);
  }
}

#define CHECK(condition) Check((condition), __LINE__)

using Descriptor = FlutterDesktopGpuSurfaceDescriptor;
using guidecast::TexturePublication;
using guidecast::TextureRegistration;
using Ref = FlutterDesktopTextureRegistrarRef;
using namespace std::chrono_literals;

// The actual Windows registrar stores the callback and opaque data and
// completes on the raster thread (or inline if it cannot post the task).
struct Registrar {
  int64_t id = (int64_t{1} << 36) + 7;
  int attaches = 0;
  int marks = 0;
  int detaches = 0;
  bool immediately = false;
  std::function<bool()> mark;
  std::function<void()> after_inline;
  FlutterDesktopGpuSurfaceTextureConfig config{};
  void (*completion)(void*) = nullptr;
  void* context = nullptr;

  Ref Handle() { return reinterpret_cast<Ref>(this); }
  static Registrar& Get(Ref ref) { return *reinterpret_cast<Registrar*>(ref); }

  static int64_t Attach(Ref ref, const FlutterDesktopTextureInfo* info) {
    auto& self = Get(ref);
    CHECK(++self.attaches == 1);
    CHECK(info && info->type == kFlutterDesktopGpuSurfaceTexture);
    const auto& config = info->gpu_surface_config;
    CHECK(config.struct_size == sizeof(config));
    CHECK(config.type == kFlutterDesktopGpuSurfaceTypeD3d11Texture2D);
    CHECK(config.callback && config.user_data);
    if (self.id > 0) self.config = config;
    return self.id;
  }

  static bool Mark(Ref ref, int64_t id) {
    auto& self = Get(ref);
    CHECK(self.id == id && self.attaches == 1 && self.detaches == 0);
    ++self.marks;
    return !self.mark || self.mark();
  }

  static void Detach(Ref ref, int64_t id, void (*callback)(void*), void* data) {
    auto& self = Get(ref);
    CHECK(self.id == id && self.attaches == 1 && ++self.detaches == 1);
    CHECK(callback && data);
    self.completion = callback;
    self.context = data;
    CHECK(!self.Acquire());
    if (self.immediately) {
      self.Complete();
      if (self.after_inline) self.after_inline();
    }
  }

  static guidecast::WindowsTextureApi Api() { return {Attach, Mark, Detach}; }

  const Descriptor* Acquire() {
    CHECK(config.callback && config.user_data);
    return config.callback(480, 270, config.user_data);
  }

  void Complete() {
    CHECK(completion && context);
    config = {};
    completion(context);
    completion = nullptr;
    context = nullptr;
  }
};

#ifdef _WIN32
using Microsoft::WRL::ComPtr;

struct Producer {
  guidecast::D3d11Texture output;
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;

  Producer() {
    CHECK(SUCCEEDED(D3D11CreateDevice(
        nullptr, D3D_DRIVER_TYPE_WARP, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
        nullptr, 0, D3D11_SDK_VERSION, &device, nullptr, &context)));
  }

  bool Draw(UINT width, UINT height, bool red,
            DXGI_FORMAT format = DXGI_FORMAT_B8G8R8A8_UNORM,
            guidecast::RegisteredD3d11Texture* registered = nullptr) {
    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = 1;
    desc.ArraySize = 1;
    desc.Format = format;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
    ComPtr<ID3D11Texture2D> texture;
    CHECK(SUCCEEDED(device->CreateTexture2D(&desc, nullptr, &texture)));
    ComPtr<ID3D11RenderTargetView> target;
    CHECK(SUCCEEDED(device->CreateRenderTargetView(texture.Get(), nullptr,
                                                    &target)));
    const float rgba[] = {red ? 1.f : 0.f, 0.f, red ? 0.f : 1.f, 1.f};
    context->ClearRenderTargetView(target.Get(), rgba);
    // Readback below is ordered on this same immediate context.
    if (registered) {
      return registered->Publish(texture.Get()) == TexturePublication::kMarked;
    }
    return output.Publish(texture.Get());
  }

  void Invalid() {
    CHECK(!output.Publish(nullptr));
    CHECK(!Draw(320, 180, false, DXGI_FORMAT_R8G8B8A8_UNORM));
  }

  void Read(const Descriptor* surface, bool red) {
    // Read only through the borrowed callback handle. Producer references to
    // this surface and render target have already gone out of scope.
    auto* texture = static_cast<ID3D11Texture2D*>(surface->handle);
    D3D11_TEXTURE2D_DESC desc{};
    texture->GetDesc(&desc);
    CHECK(desc.Width == surface->width && desc.Height == surface->height);
    CHECK(desc.Format == DXGI_FORMAT_B8G8R8A8_UNORM);
    desc.Usage = D3D11_USAGE_STAGING;
    desc.BindFlags = 0;
    desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    ComPtr<ID3D11Texture2D> staging;
    CHECK(SUCCEEDED(device->CreateTexture2D(&desc, nullptr, &staging)));
    context->CopyResource(staging.Get(), texture);
    D3D11_MAPPED_SUBRESOURCE mapped{};
    CHECK(SUCCEEDED(context->Map(staging.Get(), 0, D3D11_MAP_READ, 0,
                                 &mapped)));
    for (UINT y : {0u, desc.Height / 2, desc.Height - 1}) {
      const auto* row = static_cast<const uint8_t*>(mapped.pData) +
                        y * mapped.RowPitch;
      for (UINT x : {0u, desc.Width / 2, desc.Width - 1}) {
        const auto* pixel = row + x * 4;
        CHECK(pixel[0] == (red ? 0 : 255) && pixel[1] == 0);
        CHECK(pixel[2] == (red ? 255 : 0) && pixel[3] == 255);
      }
    }
    context->Unmap(staging.Get(), 0);
  }
};
#else
// On Linux exercise the exact Flutter callback and reference lifetimes only.
// The Windows build above always requires D3D11 WARP and staging readback.
struct Producer {
  struct Probe : guidecast::WindowsTexture {
    using WindowsTexture::PublishBgra;
  } output;
  std::weak_ptr<bool> latest;

  bool Draw(unsigned width, unsigned height, bool red) {
    auto value = std::make_shared<bool>(red);
    latest = value;
    return output.PublishBgra(value, width, height);
  }

  void Invalid() { CHECK(!output.PublishBgra(nullptr, 320, 180)); }

  void Read(const Descriptor* surface, bool red) {
    CHECK(*static_cast<bool*>(surface->handle) == red);
  }
};
#endif

void Release(const Descriptor* surface) {
  const auto width = surface->width;
  const auto height = surface->height;
  surface->release_callback(surface->release_context);
  CHECK(surface->visible_width == width && surface->visible_height == height);
}

// Exercise the ownership protocol on every platform. Windows also runs
// real D3D11 frame publication through the same registration below.
struct ProbeTexture : guidecast::WindowsTexture {
  bool Publish(std::shared_ptr<bool> frame) {
    return PublishBgra(std::move(frame), 320, 180);
  }
};
using Registration = guidecast::WindowsTextureRegistration<ProbeTexture>;

void RegistrationFailures() {
  const auto api = Registrar::Api();
  Registration missing(nullptr, api);
  CHECK(missing.Status() == TextureRegistration::kMissingRegistrar);
  CHECK(!missing.Unregistered().valid());
  for (int rejected : {-1, 0}) {
    Registrar registrar;
    registrar.id = rejected;
    {
      Registration binding(registrar.Handle(), api);
      CHECK(binding.Status() == TextureRegistration::kRejected);
      CHECK(binding.Id() == -1 && !binding.Unregistered().valid());
      CHECK(binding.Publish(std::make_shared<bool>()) ==
            TexturePublication::kStopped);
    }
    CHECK(registrar.marks == 0 && registrar.detaches == 0);
  }
  Registrar registrar;
  registrar.immediately = true;
  registrar.mark = [] { return false; };
  {
    Registration binding(registrar.Handle(), api);
    registrar.after_inline = [&] {
      CHECK(binding.Unregistered().wait_for(0s) == std::future_status::timeout);
    };
    CHECK(binding.Publish(nullptr) == TexturePublication::kInvalidFrame);
    CHECK(registrar.marks == 0);
    CHECK(binding.Publish(std::make_shared<bool>()) ==
          TexturePublication::kMarkFailed);
    CHECK(binding.Unregistered().wait_for(0s) == std::future_status::ready);
    binding.Unregistered().get();
    CHECK(binding.Publish(std::make_shared<bool>()) ==
          TexturePublication::kStopped);
  }
  CHECK(registrar.marks == 1 && registrar.detaches == 1);
}

void DeferredRetirement() {
  Registrar registrar;
  std::shared_future<void> finished;
  const Descriptor* held;
  std::weak_ptr<bool> original;
  {
    Registration binding(registrar.Handle(), Registrar::Api());
    CHECK(binding.Status() == TextureRegistration::kRegistered);
    CHECK(binding.Id() == registrar.id && !registrar.Acquire());
    finished = binding.Unregistered();
    auto frame = std::make_shared<bool>(true);
    original = frame;
    CHECK(binding.Publish(std::move(frame)) == TexturePublication::kMarked);
    held = registrar.Acquire();
    CHECK(held && held->handle);
    CHECK(binding.Publish(std::make_shared<bool>()) ==
          TexturePublication::kMarked);
    CHECK(registrar.marks == 2);
    // Destruction must stop and request removal without blocking the owner.
  }
  CHECK(registrar.detaches == 1 && !registrar.Acquire());
  CHECK(finished.wait_for(0s) == std::future_status::timeout);
  CHECK(!original.expired() && *static_cast<bool*>(held->handle));
  Release(held);
  CHECK(original.expired() && !registrar.Acquire());
  CHECK(finished.wait_for(0s) == std::future_status::timeout);

  // A delayed completion must not stop a replacement registration.
  Registrar next;
  ++next.id;
  next.immediately = true;
  Registration replacement(next.Handle(), Registrar::Api());
  CHECK(replacement.Publish(std::make_shared<bool>()) ==
        TexturePublication::kMarked);
  std::thread raster([&] { registrar.Complete(); });
  raster.join();
  CHECK(finished.wait_for(0s) == std::future_status::ready);
  finished.get();
  const auto* current = next.Acquire();
  CHECK(current && !*static_cast<bool*>(current->handle));
  Release(current);
  replacement.Stop();
  replacement.Stop();
  CHECK(next.detaches == 1 && next.marks == 1);
}

void StopDuringMark() {
  Registrar registrar;
  Registration binding(registrar.Handle(), Registrar::Api());
  std::promise<void> entered, resume;
  auto waiting = resume.get_future();
  registrar.mark = [&] {
    // The publication must already be visible inside the registrar call.
    const auto* visible = registrar.Acquire();
    CHECK(visible);
    Release(visible);
    entered.set_value();
    CHECK(waiting.wait_for(5s) == std::future_status::ready);
    return true;
  };
  auto started = entered.get_future();
  std::thread producer([&] {
    CHECK(binding.Publish(std::make_shared<bool>()) ==
          TexturePublication::kMarked);
  });
  CHECK(started.wait_for(5s) == std::future_status::ready);
  binding.Stop();
  CHECK(!registrar.Acquire() && registrar.detaches == 0);
  CHECK(binding.Publish(std::make_shared<bool>()) ==
        TexturePublication::kStopped);
  resume.set_value();
  producer.join();
  CHECK(registrar.marks == 1 && registrar.detaches == 1);
  registrar.Complete();
  CHECK(binding.Unregistered().wait_for(0s) == std::future_status::ready);
  binding.Unregistered().get();
}

#ifdef _WIN32
void RegisteredReadback(Producer& producer) {
  Registrar registrar;
  guidecast::RegisteredD3d11Texture binding(registrar.Handle(), Registrar::Api());
  CHECK(binding.Id() == registrar.id);
  CHECK(!producer.Draw(320, 180, true, DXGI_FORMAT_R8G8B8A8_UNORM, &binding));
  CHECK(!registrar.Acquire() && registrar.marks == 0);
  for (UINT height : {480u, 720u, 1080u, 2160u}) {
    const auto width = height == 480 ? 720 : height * 16 / 9;
    for (bool red : {true, false}) {
      CHECK(producer.Draw(width, height, red, DXGI_FORMAT_B8G8R8A8_UNORM,
                          &binding));
      const auto* surface = registrar.Acquire();
      CHECK(surface && surface->width == width && surface->height == height);
      producer.Read(surface, red);
      Release(surface);
    }
  }
  CHECK(registrar.attaches == 1 && registrar.marks == 8);
  const auto* held = registrar.Acquire();
  CHECK(held);
  binding.Stop();
  CHECK(!registrar.Acquire() && registrar.detaches == 1);
  producer.Read(held, false);
  Release(held);
  registrar.Complete();
  CHECK(binding.Unregistered().wait_for(0s) == std::future_status::ready);
}
#endif
}  // namespace

int main() {
  RegistrationFailures();
  DeferredRetirement();
  StopDuringMark();
  Producer producer;
  const auto info = producer.output.Info();
  CHECK(info.type == kFlutterDesktopGpuSurfaceTexture);
  const auto& config = info.gpu_surface_config;
  CHECK(config.struct_size == sizeof(config));
  CHECK(config.type == kFlutterDesktopGpuSurfaceTypeD3d11Texture2D);
  CHECK(config.callback && config.user_data);
  auto acquire = [&] { return config.callback(480, 270, config.user_data); };
  auto picture = [&](size_t width, size_t height, bool red) {
    const auto* frame = acquire();
    CHECK(frame && frame->struct_size == sizeof(Descriptor));
    CHECK(frame->handle && frame->release_callback && frame->release_context);
    CHECK(frame->format == kFlutterDesktopPixelFormatBGRA8888);
    CHECK(frame->width == width && frame->height == height);
    producer.Read(frame, red);
    return frame;
  };

  CHECK(!acquire());
  for (unsigned height : {480u, 720u, 1080u, 2160u}) {
    const auto width = height == 480 ? 720 : height * 16 / 9;
    for (int i = 0; i < 4; ++i) {
      CHECK(producer.Draw(width, height, i % 2 == 0));
      Release(picture(width, height, i % 2 == 0));
    }
  }
  // Hold the last blue 4K picture while the producer replaces pending frames.
  const auto* held = picture(3840, 2160, false);
#ifndef _WIN32
  auto original = producer.latest;
#endif
  std::thread writer([&] {
    for (int i = 0; i < 9; ++i) {
      CHECK(producer.Draw(320, 180, false));
    }
    CHECK(producer.Draw(640, 360, true));
    producer.Invalid();
  });
  writer.join();
  CHECK(!acquire());
  CHECK(held->width == 3840 && held->height == 2160);
  producer.Read(held, false);
  Release(held);
#ifndef _WIN32
  CHECK(original.expired());
#endif
  const auto* latest = picture(640, 360, true);
  auto* identity = latest->handle;
  Release(latest);
  // A repeated raster request for a paused frame must still work.
  const auto* paused = picture(640, 360, true);
  CHECK(paused->handle == identity);
  producer.output.Stop();
  producer.output.Stop();
  CHECK(!acquire());
  producer.Read(paused, true);
  Release(paused);
#ifndef _WIN32
  CHECK(producer.latest.expired());
#endif
  CHECK(!producer.Draw(640, 360, false));
  CHECK(!acquire());
#ifdef _WIN32
  RegisteredReadback(producer);
  std::puts("D3D11 WARP texture readback and registrar checks passed.");
#else
  std::puts("Portable Flutter texture callback and registrar checks passed.");
#endif
}
