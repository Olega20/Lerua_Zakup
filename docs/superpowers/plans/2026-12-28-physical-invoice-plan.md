# Supplier Physical Invoice Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Accept one physical supplier invoice once, then route goods safely to all intended warehouses; split multiple paper invoices manually.
**Architecture:** Calendar retains immutable line destination and independent split group; existing API dispatcher runs durable dependent steps with exact external codes, safe reconciliation and business-side plan snapshot preserved in backups.
**Tech Stack:** Flutter/Dart, sqflite, existing MoySkladApiClient and API task queue.
**Spec:** `docs/superpowers/specs/2026-12-28-physical-invoice-design.md`.

## Global Constraints
No live MS calls during tests. Existing +71 unchanged; +72 on main only; no publication until root approves. Existing XLSX protections unchanged. Every mutation guarded; no auto retry unknown result.

## Review Focus
- Same item in two stores; actual quantities kept as separate source rows and routed correctly.
- Backup restored after supply succeeds but before movement confirmation; exact lookup before retry, no duplication.
- Supplier already received request but no MS receipt: split locally preserving status, no resend.
- Concurrent partial split and queue acceptance: stale snapshot fails transaction.
- Large font, narrow screen, confirmation warning/total and planned steps visible before acceptance.

### Task 1: Physical invoice plan and durable queue (backend)
**Files:** `lib/features/references/data/reference_data_repository.dart`; new focused domain/data planner in `lib/features/calendar/domain/`; `lib/core/storage/app_database.dart`; `lib/features/connectivity/data/api_task_repository.dart`, `api_task_dispatcher.dart`; `lib/features/backup/data/backup_service.dart` + existing backup tests; queue recovery UI `lib/features/references/presentation/reference_screens.dart` if needed. No calendar UI/repository edits.
**Interfaces:** Keep `createSupplierReceipts({required List<Map<String,Object?>> items})` callable from UI, return `status`, `accepted_documents`, `total_documents`, `line_count` plus per-step plan state/count. Expose status query and safe retry/reconcile for the actual pending batch. Document exact signature to UI owner. Planner accepts original line map + displayed qty, cents, useBaseUnit, no mutation.
- [ ] Red tests: single/mixed stores, duplicate product, exact base conversion and cents, conflict org/supplier/missing stores, one initial supply request; next move only after verified preceding result.
- [ ] Red tests: lost response, missing id/invalid result, failure in move2, restart, exact externalCode reconciliation, retry only failed step, queue cleanup and backup restore hold uncertain plans.
- [ ] Implement immutable plan and migration, transaction reserve+enqueue; dispatcher stage-aware completion; reconcile exact readback and safe explicit retry; backup/cleanup and generic actions protection.
- [ ] Green tests using fake adapter only; run focused queue/repository/backup tests and report API signatures.

### Task 2: Persistent manual invoice split (calendar data)
**Files:** `lib/features/calendar/data/calendar_repository.dart`, focused split tests; no queue/backup/main UI edits.
**Interfaces:** `splitSupplierInvoice({required int supplierId, required DateTime date, required List<int> groupLineIds, required Map<int,double> selectedDisplayQuantities}) -> Future<int>` return newly-created isolated group operation ID; qty map in line's displayed unit, whole line default. Validate snapshot and original group, preserve exact local totals and current request status, no MS network. Expose result to UI.
- [ ] Red tests: multi-/single-warehouse selected lines, partial same product custom unit, unchanged dates/warehouse/location/quantity totals and status, independent group identity; pending/received/missing/invalid and concurrent stale refusal.
- [ ] Implement transaction, no history deletion or collapse. Preserve ordinary group semantics and split UID isolation.
- [ ] Green focused tests; report contract.

### Task 3: UX and integration
**Files:** `lib/features/calendar/presentation/full_calendar_screen.dart`, focused calendar UI tests; optional split dialog widget. Keep existing acceptance confirmation guard.
- [ ] Red tests: original destination retained, preview primary and planned destinations, cancellation no API, confirm once, chain pending blocks mutations, split selected rows/partial quantity and rejects invalid values.
- [ ] Integrate backend APIs and manual split, show chain states and explicit safe retry/reconcile, retain current compact UI and statuses.
- [ ] Green focused and responsive tests, user flow via AVD.

### Task 4: Verify and package
- [ ] Independent code review safety across migrations, queue and calendar; fix red flags with regression tests.
- [ ] Bump `pubspec.yaml` 1.2.60+72. Full analyzer/Flutter tests/CI. Real Android13 AVD with sanitized catalog and offline synthetic documents; ensure status and confirmation, no real POST. Build signed release, verify manifest/hash/signature. Stop before publication pending root review.
