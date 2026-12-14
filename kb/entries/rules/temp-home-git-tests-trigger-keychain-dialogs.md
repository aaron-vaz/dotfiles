---
name: temp-home-git-tests-trigger-keychain-dialogs
description: On macOS, tests that run git with a temporary HOME show "keychain cannot be found to store git" dialogs to the user; export GIT_CONFIG_NOSYSTEM=1 (the system gitconfig sets credential.helper=osxkeychain).
type: feedback
tags: [testing, git, macos, keychain, agents, safety]
status: active
---

Export `GIT_CONFIG_NOSYSTEM=1` in every test that runs `git` (or TPM) with a temporary `HOME`.

**Why:** Homebrew's system gitconfig sets `credential.helper=osxkeychain`. A temporary `HOME` has no keychain. TPM clones `https://git::@github.com/...`, so git calls the helper's `store` even for a public repo, and macOS shows a dialog with a "Reset To Defaults" button. On 2026-12-12 Aaron saw these repeatedly and thought the keychain was broken. `GIT_CONFIG_GLOBAL=/dev/null` does not turn off the system config.

**How to apply:** Put it next to the temp `HOME` setup, and in every subagent brief that runs install scripts.

## Related

- [[tmux-tests-need-explicit-socket]]
