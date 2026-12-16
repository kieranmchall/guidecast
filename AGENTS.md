# Guidecast development rules

- Read [the architecture](ARCHITECTURE.md) and [design system contract](DESIGN_SYSTEM.md) before UI work.
- Compose all app UI through the public shared design library. Keep every visual value, margin, control, icon and interaction style there. No direct toolkit styling, magic numbers, hex colours, local overrides or lint bypasses.
- Add missing roles and components to the library with tests. Include the design checks and relevant desktop and TV visual evidence in UI changes.
