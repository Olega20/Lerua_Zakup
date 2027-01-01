# UI audit test APK implementation plan

Approved scope: implement the Jan 1 screen audit, isolated staging build on ec77748 (no push).
- Add failing widget regressions for order list quantity/context and inventory wrap/status.
- Keep keypad in flow; reserve the vertical list viewport, introduce opaque keypad surface, a clear editable field in the order and transfer list, concise warehouse/location context in purchase/order/transfer.
- Preserve inventory scroll focus via per-line measured heights while adapting long labels; retain item keys and counts.
- Make warehouse-selected labels wrap, scope picker searchable with fixed footer and count; retain existing voice state/IDs and controls.
- Flatten calendar nested cards, improve home primary/secondary menu spacing and statuses, group settings.
- Verify old tests for functional behaviors and new UI regressions; use signed APK build +81 and test synthetic offline emulator only.
- No changes to data sync and credentials, no network business API, no release publish.
