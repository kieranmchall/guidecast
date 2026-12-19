#include "../src/windows_texture.h"

#include <cstdio>
#include <cstdlib>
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
            DXGI_FORMAT format = DXGI_FORMAT_B8G8R8A8_UNORM) {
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
}  // namespace

int main() {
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
  std::puts("D3D11 WARP texture readback and lifetime checks passed.");
#else
  std::puts("Portable Flutter texture callback lifetime checks passed.");
#endif
}
