# Supplier-link Excel Implementation Plan

> **For agentic workers:** execute task-by-task with TDD and verify using the entry point.

**Goal:** safe XLSX exchange and pending-only supplier correction.

**Architecture:** a repository-like service on AppDatabase reads/writes local SQLite and owns export, parsing, preview and atomic import. Dedicated UI uses Android picker and system share; no server/API dependency.

**Tech Stack:** Dart Flutter, excel 4.0.6, sqflite, existing MethodChannel and Share.

**Spec:** docs/superpowers/specs/2026-12-28-supplier-links-design.md

## Global Constraints
- Main only; preserve +70 release, candidate 1.2.59+71. No live MS operations. User explicitly approved preview, conservative org conflict handling and confirmation.
- Real UI verification only on network-disabled dedicated AVD with sanitized fixture.

## Review Focus
- Duplicate/stale/unknown ID, ambiguous names, formula cells, blank vs remove; block invalid import.
- Preview changes before commit; transaction revalidates exact plan, rollback on stale.
- Sent/accepted/uncertain rows protected; target with sent/different date gets separate operation.
- Org/payment mismatch skips pending calendar lines and surfaces warning; master can change explicitly.
- Small screen, long strings and large text; visible summary, confirmation, no unsafe automatic action.

### Task 1: Repository/service
- [ ] Write `test/features/references/supplier_links_service_test.dart` red tests for export, import, master and pending only, blocked rows, conflicts, stale preview and grouping.
- [ ] Implement `SupplierLinksService` in `lib/features/references/data/supplier_links_service.dart` with `exportWorkbook()`, `previewWorkbook(List<int>)`, `applyPreview(SupplierLinksPreview)`, typed changes and issues. All DB writes atomic.
- [ ] Run focused tests.

### Task 2: App workflow
- [ ] Test screen export/import, preview, confirm, conflict block, cancellation, stale handling.
- [ ] Add `supplier_links_screen.dart`, `OtherActionsScreen` entry, Android picker for XLSX, bounded read; use existing share service. Show count, old/new, skipped reasons, confirmation; do not require MS connectivity.
- [ ] Validate file interoperability with local fixture.

### Task 3: Actual emulator graphical audit
- [ ] Build/test on disposable Android AVD, test sanitized catalog and local docs. Validate import/reassign/preview, nonmodified history.
- [ ] Inspect all main routes 320/360dp, large font and dark theme, compact keyboard, scrolling; record screenshots and regressions, fix actionable issues.
- [ ] Run full suite/analyze, bump +71, build APK, verify signature/version/CI; report to root prior to publication.