#include "../runner/power_lifecycle.h"

#include <cstdio>
#include <cstdlib>

namespace {
using guidecast::PowerEvent;
using guidecast::PowerLifecycle;

void Check(bool condition, int line) {
  // Release builds also run this contract. Keep checks active under NDEBUG.
  if (!condition) {
    std::fprintf(stderr, "Windows power contract failed at line %d\n", line);
    std::exit(EXIT_FAILURE);
  }
}

#define CHECK(condition) Check((condition), __LINE__)

}  // namespace

int main() {
#ifdef _WIN32
  using guidecast::WindowPowerEvent;
  CHECK(WindowPowerEvent(WM_POWERBROADCAST, PBT_APMSUSPEND) ==
        PowerEvent::kSuspend);
  CHECK(WindowPowerEvent(WM_POWERBROADCAST, PBT_APMRESUMESUSPEND) ==
        PowerEvent::kUserResume);
  CHECK(WindowPowerEvent(WM_POWERBROADCAST, PBT_APMRESUMEAUTOMATIC) ==
        PowerEvent::kAutomaticResume);
  CHECK(WindowPowerEvent(WM_POWERBROADCAST, PBT_APMPOWERSTATUSCHANGE) ==
        PowerEvent::kOther);
  CHECK(WindowPowerEvent(WM_ACTIVATE, WA_INACTIVE) == PowerEvent::kOther);
  CHECK(WindowPowerEvent(WM_ACTIVATE, WA_ACTIVE) == PowerEvent::kActivate);
  CHECK(WindowPowerEvent(WM_ACTIVATE, WA_CLICKACTIVE) == PowerEvent::kActivate);
  CHECK(WindowPowerEvent(WM_ACTIVATE, MAKEWPARAM(WA_ACTIVE, 1)) ==
        PowerEvent::kOther);
  CHECK(WindowPowerEvent(WM_KILLFOCUS, 0) == PowerEvent::kOther);
  CHECK(WindowPowerEvent(WM_CLOSE, PBT_APMSUSPEND) == PowerEvent::kOther);
#endif

  constexpr auto suspend = PowerEvent::kSuspend;
  constexpr auto automatic = PowerEvent::kAutomaticResume;
  constexpr auto resume = PowerEvent::kUserResume;
  constexpr auto activate = PowerEvent::kActivate;
  PowerLifecycle window;
  CHECK(window.Update(resume, true, true).empty());
  CHECK(window.Update(activate, true, true).empty());
  CHECK(window.Update(suspend, true, true) == "AppLifecycleState.hidden");
  CHECK(window.Update(PowerEvent::kOther, true, true).empty());
  CHECK(window.Update(activate, true, true).empty());
  CHECK(window.Update(automatic, true, true).empty());
  CHECK(window.Update(automatic, true, true).empty());
  CHECK(window.Update(resume, true, false) == "AppLifecycleState.inactive");
  CHECK(window.Update(resume, true, false) == "AppLifecycleState.inactive");
  CHECK(window.Update(automatic, true, false).empty());
  CHECK(window.Update(activate, false, true).empty());
  CHECK(window.Update(activate, true, true) == "AppLifecycleState.resumed");
  CHECK(window.Update(resume, true, true).empty());
  CHECK(window.Update(activate, true, true).empty());

  // A second sleep may arrive before focus has returned. A new runner must
  // never inherit this runner's pending restoration.
  CHECK(window.Update(suspend, false, false) == "AppLifecycleState.hidden");
  CHECK(window.Update(automatic, false, false).empty());
  CHECK(window.Update(suspend, true, false) == "AppLifecycleState.hidden");
  CHECK(window.Update(activate, true, true).empty());
  CHECK(PowerLifecycle().Update(resume, true, true).empty());
  CHECK(window.Update(resume, true, true) == "AppLifecycleState.resumed");
  CHECK(window.Update(resume, true, true).empty());
  // A direct user wake may precede activation or another suspension.
  CHECK(window.Update(suspend, true, false) == "AppLifecycleState.hidden");
  CHECK(window.Update(resume, true, false) == "AppLifecycleState.inactive");
  CHECK(window.Update(suspend, true, false) == "AppLifecycleState.hidden");
  CHECK(window.Update(activate, true, true).empty());
  CHECK(window.Update(resume, false, false).empty());
  CHECK(window.Update(activate, true, true) == "AppLifecycleState.resumed");

  // If the user returns to a different foreground app, wait for Guidecast
  // activation. A machine wake by itself must not imply viewer presence.
  CHECK(window.Update(suspend, true, true) == "AppLifecycleState.hidden");
  CHECK(window.Update(automatic, true, false).empty());
  CHECK(window.Update(activate, true, false).empty());
  CHECK(window.Update(activate, true, true) == "AppLifecycleState.resumed");
  CHECK(window.Update(activate, true, true).empty());
  std::puts("Windows power contract passed.");
  return EXIT_SUCCESS;
}
