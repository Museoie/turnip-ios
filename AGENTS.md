# Agent instructions

## Before pushing

Before opening or updating a pull request, run the static checks locally (they work on both macOS and Linux):

```sh
swiftlint lint --strict
ci_scripts/check-directory-list.sh
ci_scripts/scan-secrets.sh
```

On macOS, also run `ci_scripts/check-privacy-manifest.sh`.

If `swiftlint` or `gitleaks` is not on `PATH`, install them into `$HOME/.local/bin` via `ci_scripts/install-swiftlint.sh "$HOME/.local"` and `ci_scripts/install-gitleaks.sh "$HOME/.local"`.

## Code review

To review a pull request, a branch diff, or a working-tree change in this
repository, follow `docs/agents/turnip-reviewer.md` as your instructions.
