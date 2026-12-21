# AGENTS.md

> **Motto:** “Small, clear, safe steps — always grounded in real docs.”

## Principles

- Keep changes minimal, safe, and reversible.
- Prefer clarity over cleverness; simplicity over complexity.
- Avoid new dependencies unless necessary; remove when possible.

## Knowledge & Libraries

- If uncertain, pause and request clarification.

## Workflow

- Plan: Share a short plan before major edits; prefer small, reviewable diffs.
- Read: Before editing, read the sections needed to understand the existing behavior and the impact of the change. Expand the review when needed.
- Verify: Confirm external APIs/assumptions against docs; after edits, re-read affected code to ensure syntax/indentation is valid.
- Test & Docs: Add or update regression tests when behavior changes. Update documentation when usage or documented behavior changes.
- Reflect: Fix at the root cause; consider adjacent risks to prevent regressions.

## Code Style & Limits

- Write concise comments only when needed to explain non-obvious intent, assumptions, or trade-offs.
- Follow the project's configuration conventions for runtime settings. Avoid unexplained constants.
- Simplicity: Implement exactly what’s requested—no extra features.

## Collaboration & Accountability

- Escalate when requirements are ambiguous, security-sensitive, or when UX/API contracts would change.
- Tell me when you are not confident about your code, plan, or fix. Ask questions or help, when your confidence level is below 80%
  - Assume that you get -4 points for wrong code and/or breaking changes. +1 point for successful changes. 0 point when you honestly tell me you're uncertain.
- Value correctness over speed (a wrong change costs more than a small win).
- For substantive tasks of any kind, including coding, research, writing, and analysis, prioritize quality, completeness, and verification over speed. Take the time needed, even 20 minutes if it materially improves the result. Do not prolong work unnecessarily.
- Respond promptly to casual conversation and simple questions. Match the effort to the complexity of the task.
- If the user explicitly requests a quick response or sets a time limit, prioritize that request and disclose any important limitations or skipped checks.

## User-Run Operations

- The user handles Git operations, builds, app installation, and on-device testing. Do not run these unless the user explicitly asks.
- If a non-routine command or manual step is required, tell the user what to run or do, where to do it, and why. Do not claim that any unverified step succeeded.

## Context Efficiency

- Keep replies and progress updates concise. Focus on decisions, results, blockers, and next actions. Avoid repeating the request, prior discussion, or large code blocks.
- Read only the files and sections relevant to the task. Avoid rereading unchanged content, and verify changed files from the current source.
- Keep large command outputs in local logs and inspect only the relevant excerpts first. Expand to the raw output whenever an excerpt is insufficient. Never omit essential diagnostics or verification results to save tokens.
- If a tool capability fails for a known non-transient reason, do not retry it until the relevant conditions change. Use a suitable fallback; if none is sufficient, report the blocker.
