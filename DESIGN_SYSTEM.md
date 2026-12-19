# Guidecast design system

All app-owned UI comes from the public API of `packages/shared/design_system`. Use [Flutter Material 3](https://docs.flutter.dev/ui/design/material) inside that package for controls, colour roles and typography. Guidecast owns large-screen spacing, focus, navigation chrome and media components. Apply the same rules to the Flutter host, every feature, overlays, errors, dialogs and test harnesses that render app UI.

## One source for every visual decision

1. **Foundations** are private to the library. Keep named primitive values in a single foundations module. Use named Material colour roles from a centrally configured [ColorScheme](https://api.flutter.dev/flutter/material/ColorScheme-class.html). No handwritten hex colours anywhere, including in the library. No RGB, HSL, integer or string colour workarounds. Start with a dark scheme from a named Material swatch.
2. **Semantic tokens** map foundations to purposes such as page inset, poster gap, title, muted text, focus outline, active channel and video scrim. Use [ThemeExtension](https://api.flutter.dev/flutter/material/ThemeExtension-class.html) internally for roles beyond Material. Maintain one definition per role. No raw scale exports, locally copied values or screen-specific theme overrides.
3. **Components** consume roles. Expose typed variants, slots, content, state and callbacks. Do not expose arbitrary padding, colour, size, decoration or text-style overrides. Keep Material types and private tokens out of the public API.
4. **Features** describe what is displayed and what the viewer can do. Compose library components and semantic layout variants. When a role or component is missing, add it to the library with tests in the same change before using it. No local substitute, even for a single screen.

The design system has no dependency on a feature, provider, database or Bloc. A feature adapts view state to component inputs and maps callbacks to intents. The host installs the library’s root widget. Only the library constructs the app theme, visual widgets and custom painters.

## Standard spacing

Use logical pixels. Start with a four-unit grid and an eight-unit default gap. The private spacing scale is 0, 4, 8, 12, 16, 24, 32, 48 and 64. The following values define initial roles in the library. Feature code uses the role through its component.

| Role | Desktop | TV | Compact TV |
| --- | ---: | ---: | ---: |
| Page margin on each side | 24 | 48 | 24 |
| Full-screen control margin | 24 | 48 | 48 |
| Gap between major sections | 32 | 32 | 12 |
| Panel content inset | 16 | 16 | 16 |
| Browse content inset | 16 | 16 | 12 |
| Gap between posters or cards | 16 | 16 | 12 |
| Gap between related controls | 8 | 8 | 8 |
| Gap between an icon and label | 8 | 8 | 8 |
| Tight gap within metadata | 4 | 4 | 4 |

Use 960 × 540 logical pixels as the TV baseline. TV windows below 640 logical pixels high with an aspect ratio of 16:10 or wider use compact roles. Desktop windows use desktop roles at the same size. Keep the minimum TV target at 48 logical pixels and respect system text scaling. Check Home and the guide at 720p (213 dpi), 1080p (320 dpi), 4K (640 dpi) and on a 4K output with a 1080p UI. Retain coverage at 1280 × 720 logical pixels.

Apply page margins once in the page shell. Honour the greater of the safe area and the page margin on each edge. Nested sections never add the page margin again. The Live TV, Movies and Series browse shell fills the system safe area. Keep spacing inside the rail and group list and between the panes, with no outer page margin. Video can fill the viewport. Player controls stay within safe insets. Resolve platform, window width, text scale, reduced motion and focus state centrally. A narrow window uses a library layout variant. Features cannot choose their own breakpoints.

Centralise all other visual values too. This includes typography and line heights, icons, image fit and aspect ratios, radii, borders, elevation, shadows, opacity, gradients, animation curves and durations, target sizes, focus rings, scroll behaviour and responsive constraints. Keep normal, focused, hovered, pressed, selected, playing, locked, disabled, loading, empty and error states visually consistent. Focus must remain distinct from selection, visible over video and legible with large text.

## Composition rules

The sign-in story should only need composition like this. These names illustrate the intended API.

```dart
GcPage(
  title: labels.signIn,
  body: GcForm(
    children: [
      GcTextField(label: labels.server, onChanged: onServerChanged),
      GcPasswordField(label: labels.password, onChanged: onPasswordChanged),
      GcPrimaryButton(label: labels.signIn, onPressed: onSignIn),
    ],
  ),
)
```

The page owns margins. The form owns gaps. The button owns its minimum target, typography, focus treatment and colours. The same rule applies to guide rows, programme cells, poster shelves, preview frames, playback controls and PIN dialogs. Build these components in the library as their stories land.

- Outside the library, allow only non-visual Flutter plumbing from a narrow symbol allowlist, such as Widget, BuildContext, lifecycle, keys, focus handles and Bloc bindings. Do not build raw Material, Cupertino or Flutter layout, text, icon, paint or styling widgets. Do not re-export toolkit widgets through the library.
- Keep visual numbers and colours out of feature and host code, including local constants, zero insets, inline arithmetic, colour aliases and local extensions. Inside the library, all fixed visual numbers come from named foundations. Components use semantic roles.
- Keep domain data in its own layer. Pass programme start and end times, progress and artwork references as data. The library computes cell widths, progress geometry and image layout. A playback checkpoint interval belongs to playback policy. An animation duration belongs to the design library. Neither is an inline magic number.
- The design library owns the typed video slot. The host supplies an unstyled surface from the [player adapter](ARCHITECTURE.md#playback). Keep the library independent of the engine and its plugin types. All frames, controls, captions styled by the app and overlays follow the same design rules. OS-owned dialogs remain platform managed.

## Required checks

Ship enforcement with the initial library, before the first screen. Run the same checks locally and in CI. The initial implementation must include the following.

1. Use resolved Dart analysis to check imports, exports and symbol ownership across every package and the host. Reject private imports, framework visual symbols, third-party UI kits, aliases and re-export bypasses. Allow approved non-visual Flutter symbols only. Use a [Dart analyzer plugin](https://dart.dev/tools/analyzer-plugins) on a compatible toolchain or a standalone analyzer check.
2. Fail CI for hard-coded visual values, hex colours, locally constructed styles or themes, and component APIs that accept arbitrary visual overrides. Check library components too. Allow named numeric primitives only in the library foundations for design values. Reject rule suppressions in consumer code.
3. Include fixtures that must fail for direct Material buttons, raw EdgeInsets, a local spacing constant, a hex colour, a colour constructor, a prefixed or re-exported widget and a local text style. Include passing fixtures for library composition, non-visual Flutter plumbing and real schedule data. Run the fixtures against the checker itself.
4. Maintain a component gallery and deterministic golden screenshots for desktop and TV with fixed fonts and controlled assets. Cover focus, selection, disabled, error, loading and enlarged text. Verify keyboard and D-pad focus traversal and accessible labels. Review changed snapshots alongside token or component changes. Never regenerate baselines automatically in CI.
5. When shared design code changes, run affected consumer widget tests as well as library tests. Demonstrate that changing a single spacing role updates all its consumers without edits to feature code.

This contract applies to all [user stories](README.md#story-index) and is part of the [architecture definition of done](ARCHITECTURE.md#definition-of-done-for-every-story).
