---
name: commit
description: Apply Conventional Commits to every Git commit in every repository. Every agent must use this skill whenever creating, reviewing, or correcting a commit message, whatever the task or workflow.
---

# Commit with Conventional Commits

This skill applies to **every Git commit in every repository**. Every agent must use it whenever preparing, reviewing, or correcting a commit message, whatever the task, change type, or workflow. Other skills may add task-specific checks, but do not replace these commit rules.

1. Inspect `git status` and the diff, including staged and unstaged changes. Identify the intended change and any unrelated user work. Never stage or include unrelated changes.
2. If the requested change is not staged, stage only the relevant paths. Review the staged diff before committing.
3. Write the subject in Conventional Commit form: `<type>(<optional scope>): <imperative summary>`. Common types include `feat`, `fix`, `docs`, `refactor`, `perf`, `test`, `build`, `ci`, and `chore`. Use a scope when it clarifies the affected area.
4. Keep the subject concise, use lowercase type/scope, and omit the final period. Add a body when context or consequences are not clear from the subject. Use a `BREAKING CHANGE:` footer for breaking changes.
5. Create a commit only when the user has asked for one. Apply these rules to every commit in a multi-commit task as well. Then report the commit hash and subject.

Examples:

- `fix(api): handle expired sessions`
- `docs: explain local development setup`
- `feat(search): add saved filters`

Do not claim the change is committed until Git confirms success. If hooks reject the commit, inspect the failure, make the relevant correction, and retry; do not bypass hooks without explicit authorization.
