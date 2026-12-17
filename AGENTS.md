# Guidecast development rules

- Read [the architecture](ARCHITECTURE.md) and [design system contract](DESIGN_SYSTEM.md) before UI work.
- Follow the [four infrastructure contracts](ARCHITECTURE.md#replaceable-infrastructure). Inject adapters at the host boundary, keep vendor APIs inside their adapters and run shared contract tests.
- Compose all app UI through the public shared design library. Keep every visual value, margin, control, icon and interaction style there. No direct toolkit styling, magic numbers, hex colours, local overrides or lint bypasses.
- Add missing roles and components to the library with tests. Include the design checks and relevant desktop and TV visual evidence in UI changes.
- Follow the [diagnostic code contract](ARCHITECTURE.md#diagnostic-codes) for new or changed errors. Preserve the operation, stage and known cause, give users a stable code to quote and test the mapping, recovery guidance and redaction.
