# Calendar request quantity editor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Correct a local unaccepted requested quantity directly from the calendar.

**Architecture:** CalendarRepository owns a guarded transaction; calendar line menu and dialog use a fresh immutable snapshot and existing reload/scroll mechanism. No new dependencies, schema migrations, or network writes.

**Tech Stack:** Flutter, Dart, SQLite/sqflite, flutter_test.

**Spec:** docs/superpowers/specs/2026-12-28-calendar-quantity-design.md

## Global Constraints

Only completed order/purchase local rows, no receipt draft fact, no remote links, no queue or uncertain history, no protected physical siblings. Preserve all metadata, same unit; positive amount, integer pieces; sent status warning and no resend. +73 local worktree only; no publication without explicit approval.

## Review Focus

Stale current requested quantity or identity, invalid/fractional pieces and conversion, receipt draft conflict, protected physical sibling, cancellation and repeated action, known/missing price, sent status remains unchanged.

### Task 1: repository
- [ ] Add failing tests in test/features/calendar/data/calendar_repository_test.dart or focused new file: custom units exact conversion, integer pieces, stale expected snapshot, sent acknowledgment, queued/accepted/remote/draft and sibling guards, metadata unchanged.
- [ ] Run RED; implement Future<void> changeRequestLineQuantity({required Map<String,Object?> expectedLine, required double displayQuantity, required DateTime expectedDate, bool acknowledgeSent=false}) in calendar_repository.dart; only transaction/local update, explicit messages and snapshot revalidation.
- [ ] Run focused GREEN, format and report.

### Task 2: UI
- [ ] Add failing widget tests for menu, cancellation and save, sent warning, protected state and small display.
- [ ] Implement compact dialog and supplier line menu, unsupplied rows where current request actions allow, using same unit/current value and exact repository validation; update estimated amount from stored base qty; reuse existing reload mechanism and preserve scroll. No duplicate calls.
- [ ] Focused GREEN then independent review, full Flutter analysis/test, signed +73 build, isolated Android QA with synthetic records; report SHA/size/version.
### Task 3: narrow receipt conversion safety (approved during review)
- [ ] RED planner + transaction test for one legacy ambiguous line, including secondary warehouse, no queue or remote action; RED widget tests for legacy error and native zero-factor quantity.
- [ ] Shared validated supplierInvoiceConversionFactor/UnitSnapshot, authoritative raw metadata validation in createSupplierReceipts, receipt UI uses safe helper & blocks ambiguous rows with clear message. Preserve known valid custom or base, no unrelated refactor.
- [ ] GREEN focused and full regressions; native isolated QA with corruption fixture, compare SQLite queue remains empty and no metadata changes.
