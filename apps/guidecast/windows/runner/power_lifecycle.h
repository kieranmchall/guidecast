#ifndef RUNNER_POWER_LIFECYCLE_H_
#define RUNNER_POWER_LIFECYCLE_H_

#include <string_view>

#ifdef _WIN32
#include <windows.h>
#endif

namespace guidecast {

enum class PowerEvent {
  kOther,
  kSuspend,
  kAutomaticResume,
  kUserResume,
  kActivate,
};

#ifdef _WIN32
inline PowerEvent WindowPowerEvent(UINT message, WPARAM event) {
  if (message == WM_POWERBROADCAST) {
    if (event == PBT_APMSUSPEND) return PowerEvent::kSuspend;
    if (event == PBT_APMRESUMESUSPEND) return PowerEvent::kUserResume;
    if (event == PBT_APMRESUMEAUTOMATIC) return PowerEvent::kAutomaticResume;
  }
  if (message == WM_ACTIVATE && HIWORD(event) == 0 &&
      (LOWORD(event) == WA_ACTIVE || LOWORD(event) == WA_CLICKACTIVE)) {
    return PowerEvent::kActivate;
  }
  return PowerEvent::kOther;
}
#endif

// Flutter tracks window visibility and focus, but a PC can sleep without
// either changing. Fill that gap for this runner only. The signed-in host
// already stops playback, saves progress and starts the PIN timeout on hidden.
class PowerLifecycle {
 public:
  std::string_view Update(PowerEvent event, bool visible, bool foreground) {
    if (event == PowerEvent::kSuspend) {
      // Always forward a suspension. Flutter deduplicates identical states
      // and may have observed a separate focus change since the last one.
      phase_ = Phase::kSuspended;
      return "AppLifecycleState.hidden";
    }
    if (phase_ == Phase::kRunning) return {};
    if (event == PowerEvent::kAutomaticResume ||
        event == PowerEvent::kUserResume) {
      phase_ = Phase::kAwaitingViewer;
    }
    // Ordinary activation before a wake signal and unattended maintenance
    // must not end the PIN timeout. Wait for an active, visible user window.
    if (phase_ != Phase::kAwaitingViewer || !visible) return {};
    // A visible window behind another app needs frames to conceal expired
    // content. Keep the background timeout until activation.
    if (!foreground) {
      if (event == PowerEvent::kUserResume) return "AppLifecycleState.inactive";
      return {};
    }
    if (event != PowerEvent::kUserResume && event != PowerEvent::kActivate) {
      return {};
    }
    phase_ = Phase::kRunning;
    return "AppLifecycleState.resumed";
  }

 private:
  enum class Phase { kRunning, kSuspended, kAwaitingViewer };
  Phase phase_ = Phase::kRunning;
};

}  // namespace guidecast

#endif  // RUNNER_POWER_LIFECYCLE_H_
