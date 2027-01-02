# Home Dashboard Implementation Plan
> **For agentic workers:** Use superpowers:executing-plans and test-driven-development.
**Goal:** Implement approved concept 2 directly on HomeScreen.
**Architecture:** Read-only SQL local calendar rows into pure dashboard aggregation, then responsive Flutter dashboard, route refresh and initial date handover.
**Tech Stack:** Flutter, SQLite, existing Material UI. No new dependency.
**Spec:** docs/superpowers/specs/2027-01-02-home-dashboard-design.md

- [x] Add failing aggregation tests: full and partial supplier groups, cash unknown/known, upcoming date, unknown amounts not zero; read-only SQL tests.
- [x] Implement DashboardSummary.fromRows and CalendarRepository.homeDashboardRows, preserving exact identities and no writes.
- [x] Add failing widget tests for selected-date reload, 320dp/160%, dark mode, no dummy counts/loading/error, route and quick action callbacks.
- [x] Implement HomeDashboardPanel and HomeScreen loader, refresh on route return, selected date forwarded to FullCalendarScreen.
- [x] Run targeted then full Flutter tests/analyze, format and audit; commit only source and docs in isolated checkout, checkpoint bundle.

Final evidence: 574 tests passed on cloud Flutter 3.50.4; first full pass uncovered startup on unavailable SQLite, fixed and retested. No Android APK or CI publication. Initial standalone RED could not run before SDK setup; expected behavioral tests were added and exercised, and actual failing startup regression was reproduced before fix.
