# Unified voice control (+87)

User-approved: one explicit microphone activation, not three modes. Local recognition stays active across navigation and independent utterances until stopped or the app leaves foreground. Current screen determines exact navigation, warehouse/locations, operation start and local draft item input. Fully finalized utterances (not unstable partials) are required for draft data and warehouse selection. Menu-only final fallback recognizes an unambiguous explicit opener and section with common courtesy words. No inferred ambiguity, submission, deletion, posting or external write. Existing ordered/deduplicated +86 lane remains. No previous voice setting was persisted; restart/update starts OFF. Diagnostic expansion is not a mode selector.

## Verification

- [x] Isolated detached worktree from exact f44ecaafa4c20646eed497d2a3daecf0d58acc74.
- [x] RED one-mic test fails on old default; real Home compound fails on old missing opt-in; duplicate microphone control fails. Menu parser RED before implementation.
- [ ] GREEN controller, actual Home UI, concurrent independent final, safety and all existing regression tests.
- [ ] Analyze, version 1.2.72+87, exact source commit.
- [ ] Sign APK matching prior test cert; verify package/ABI/hash and offline dedicated emulator with synthetic fixture. No main/CI/publication without separate approval.