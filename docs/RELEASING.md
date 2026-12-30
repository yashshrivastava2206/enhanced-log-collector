# Releasing a new version

Work happens in the private **dev** repo; the **public** repo only ever receives `main` and
release tags (`v*`).

| Remote   | Repo                              | Receives                    |
|----------|-----------------------------------|-----------------------------|
| `dev`    | enhanced-log-collector-dev (private) | every branch and tag     |
| `public` | enhanced-log-collector (open)     | `main` and `v*` tags only   |

## Version numbers (MAJOR.MINOR.PATCH)
- Bug fix only: 4.0.0 → **4.0.1**
- New feature, still compatible: 4.0.1 → **4.1.0**
- Breaking change: 4.1.0 → **5.0.0**

## 1. Start the change (private)
```bash
git switch main
git pull dev main
git switch -c feature/short-name      # e.g. fix/rotation-bug
# ...edit files...
git add -A
git commit -m "Describe what you changed"
git push -u dev feature/short-name    # private backup, repeat as often as you like
```

## 2. Test on Linux
`bash tests/run_all_tests.sh` (or `make test`). The suite needs Linux tools such as `flock`, so run it
in WSL or on your Linux server, not in plain Git Bash.

## 3. Release
```bash
git switch main
git pull dev main
git merge --squash feature/short-name   # all your commits become one clean change
```
Then edit three places so they all show the new version, e.g. 4.0.1:
1. `VERSION`
2. `CHANGELOG.md` (add a `## [4.0.1] - YYYY-MM-DD` section above the previous one)
3. `SCRIPT_VERSION="4.0.1"` near the top of `bin/logCollector-V4.sh`

```bash
git add -A
git commit -m "Release 4.0.1: short summary"
git tag -a v4.0.1 -m "Version 4.0.1"
git push dev main
git push dev v4.0.1
git push public main
git push public v4.0.1
```

## 4. Check what is public
```bash
git ls-remote --heads public     # must list only refs/heads/main
```

## 5. Clean up
```bash
git branch -d feature/short-name
git push dev --delete feature/short-name
```
Start the next change from the updated `main` (step 1), never from an old feature branch.

## Shortcut with make (Linux, WSL or Git Bash with make installed)
`make feature NAME=x`, `make squash BRANCH=feature/x`, `make bump VERSION=4.0.1`, `make release`,
`make verify-public`. See `make help`.
