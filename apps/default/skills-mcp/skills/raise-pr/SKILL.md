---
name: raise-pr
description: Prepare and raise a pull request for changes in this repository. Always inspect and follow the applicable CONTRIBUTING.md before creating a PR.
---

# Raise a pull request

Use this skill when preparing or creating a PR for this repository.

1. Before drafting the PR, search from the repository root for `CONTRIBUTING.md` files, including case variants. Read the root guide and any guide applicable to the changed paths. Follow their branch, commit, testing, title, template, and review requirements. Re-check these files for every PR because repository guidance can change. If none exists, follow the repository's documented CI and contribution conventions.
2. Inspect the branch, working tree, complete diff against its base, and commit history. Confirm only intended changes are included. Do not overwrite or stage unrelated user changes.
3. Run the checks required by the applicable contribution guide and the repository CI guidance (`docs/ci.md`). Summarize any checks that could not be run and why.
4. Prepare a concise title and description explaining the change, motivation, implementation, and validation. Use a repository PR template if present. Call out operational or data-impacting changes and relevant rollout considerations.
5. Ensure the branch is pushed and the PR targets the correct base. Create the PR only when the user has asked you to raise it. If creation is blocked, report the concrete blocker and leave the prepared title and description ready.
6. After creation, report the PR URL, title, and check status if available.

Do not claim a PR was created until the hosting service confirms it.
