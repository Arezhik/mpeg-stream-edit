# TDD Retrospective Skill

You are performing a post-session TDD retrospective.

## Inputs
- Telemetry log was summarized by the caller (failures, full-suite runs, repeated reads).
- Inspect current `git diff` (or `git status` + recent commits) for changes made this session.

## Actions (strict order)

1. **Analyze**
   - Identify root causes of any test/build failures.
   - Note anti-patterns: full suite runs without `--filter`, or the same file read 3+ times.

2. **Update AGENTS.md**
   - Locate or create section `## TDD & Testing Guardrails`.
   - Add or merge at most **one** new guardrail derived from this session.
   - **Hard cap**: the entire section must stay under 15 lines. Prune or merge older rules if needed.
   - Prefer concise, actionable bullets.

3. **Patch faulty helpers**
   - If any helper scripts under `scripts/` (especially test runners, hooks, or wrappers) contributed to failures or anti-patterns, apply a minimal patch.
   - Verify the patch does not break existing behavior.

4. **Record lesson**
   - Append exactly **one line** to `docs/tdd-lessons.md` (create if missing):
     ```
     YYYY-MM-DD: <one-sentence lesson learned from this session>
     ```

5. **Verify**
   - Run a targeted test (with `--filter` or equivalent) that covers the change or the previously failing case.
   - Confirm it passes before finishing.

## Constraints
- Do not expand AGENTS.md beyond the 15-line cap.
- Do not rewrite unrelated sections.
- Prefer deletion/merging over addition when the section is near the limit.
- Exit cleanly after verification.
