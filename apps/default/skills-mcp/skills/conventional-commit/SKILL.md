---
name: conventional-commit
description: Apply Conventional Commits to every Git commit in this repository. Use whenever creating a commit or choosing, reviewing, or correcting a commit message, regardless of which task or change the commit belongs to.
---

# Commit with Conventional Commits

This skill applies to **all commits** created in this repository, whatever the task, change type, or workflow. Use it whenever preparing, reviewing, or correcting a commit message. Other skills may add task-specific checks, but do not replace these commit rules.

1. Inspect `git status` and the diff, including staged and unstaged changes. Identify the intended change and any unrelated user work. Never stage or include unrelated changes.
2. If the requested change is not staged, stage only the relevant paths. Review the staged diff before committing.
3. Write the subject in Conventional Commit form: `<type>(<optional scope>): <imperative summary>`. Common types include `feat`, `fix`, `docs`, `refactor`, `perf`, `test`, `build`, `ci`, and `chore`. Use a scope when it clarifies the affected area, such as `rook-ceph` or `networking`.
4. Keep the subject concise, use lowercase type/scope, and omit the final period. Add a body when context or consequences are not clear from the subject. Use a `BREAKING CHANGE:` footer for breaking changes.
5. Create the commit only when the user has asked for a commit. Apply these rules to every commit in a multi-commit task as well. Then report the commit hash and subject.

Examples:

- `fix(cilium): allow DNS to the cluster resolver`
- `docs: explain Talos configuration updates`
- `feat(immich): enable machine learning`

Do not claim the change is committed until Git confirms success. If hooks reject the commit, inspect the failure, make the relevant correction, and retry; do not bypass hooks without explicit authorization.
