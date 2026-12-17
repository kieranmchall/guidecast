# Signed-in navigation

The host gives the account view a signed-in destination. Both a first sign-in and a restored login open the same Home screen. The navigation package owns presentation state only. It has no repository, provider calls or platform key codes. Home has two shelves of shortcuts. Live TV, Movies and Series show empty states when the host supplies no browser. Search reports its availability independently of library contents until #20 provides search results. Settings can turn on control hints for this session or reset them. The full-screen display check is an in-app test pattern without playback or a native window mode change.

Use arrows or a D-pad to move, Tab to traverse in reading order, and Enter, Select or a single click to activate. Escape and Android Back first close a dialog, then the display check, then a section. Back at Home is left to the platform. A visible button also exits the display check. The shared shelf uses stable item keys to preserve focus on reorder. Removing a focused item moves to its successor, the final remaining item or the caller's fallback.

## Verification

Run `./tool/check.sh` at the workspace root. The host tests start at sign-in using a synthetic repository. Keyboard, pointer and remote sessions exercise both shelves, the settings form, a modal decision and the display check. Remote tests send Flutter D-pad and Select events and Android-style platform Back. Text entry uses Flutter's test input connection. The design suite exercises wheel and trackpad scrolling, accessibility labels, focus after list mutations and safe insets.

The [desktop and TV captures](navigation_presentation/test/goldens) show focus, selection, enlarged text, a modal and the full-screen exit. Update intentional changes with the pinned Linux SDK inside navigation_presentation using `flutter test --update-goldens`. Review the results and rerun normal checks. The separate [gallery entry point](../../../examples/gallery/lib/navigation.dart) provides a sample shelf without signing in. These are simulated layouts and input events. Native Android TV IME, physical remotes and packaged desktop window management still require target validation.
