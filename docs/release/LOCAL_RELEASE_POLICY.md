# Local-first release policy (effective 2026-12-28)

Owner decision: GitHub is used for keeping proven source code on `main` and publishing approved APK releases. Do not start GitHub Actions CI for regular development/release verification. `Pull request checks` (automatic push/PR workflow) is disabled in GitHub settings; preserve the workflow YAML and manual-only checks as historical/emergency tooling. Do not re-enable or invoke them without a new owner request. This policy supersedes older GitHub-CI gates in historical audit/checklist documents.

## Required local verification
1. Work in a clean, isolated local worktree based on current `main`; protect uncommitted user files, never force-push.
2. Reproduce bugs and write failing regression tests before fixes. Independent code review for safety-sensitive feature changes. No real service credentials, invoice or inventory writes in tests.
3. Run formatter check, `flutter analyze --no-fatal-infos`, complete `flutter test --reporter expanded --timeout=30s --concurrency=1`, and inspect exit status and logs.
4. Build `flutter build apk --release --no-pub` locally. Increase build number above the last published release. Verify package ID, version/code, signature matches installed previous release, bytes and SHA-256. Test required screens and workflows on isolated Android emulator with synthetic data or authorized sanitized catalog (not real documents, secrets). Record actual evidence and distinguish mocks from live-network verification.
5. Ask/receive owner approval for publishing the exact candidate. Fast-forward push only successful code to `main`. Publish verified APK + SHA-256, with release notes, at exact commit. Read back tag, asset size/digest and latest release URL. Do not publish intermediate candidates. Do not launch cloud CI unless explicitly requested again.
6. If local verification fails, resolve or report blocker; do not silently ship. Keep the successful source/artifact isolated if doing a later feature.

Last published release at adoption: 1.2.61+73, commit 115b5d24b5361cbbd677b2d0481f4fefa38bcab7, 453 local tests; APK verified on Android. No credentials in this policy.