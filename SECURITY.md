# Security

## Reporting a vulnerability

Please report security problems privately through **Security → Report a vulnerability** on this repository. Do not open a public issue.

## What the app does with your credentials

Claude Budget Bar reads your Claude Code access token from the macOS Keychain item `Claude Code-credentials` each time it refreshes, and sends it only to `https://api.anthropic.com/api/oauth/usage` to read your own spend and limit.

- The token is kept in memory only. It is never written to disk and never logged.
- The only file the app saves is your last spend total, in `~/Library/Application Support/ClaudeBudgetBar/last.json`.
- No analytics, and no other servers. You can check this yourself: `grep -n "https://" src/main.swift` lists every URL in the code.

## Verifying a download

Each release includes a `.sha256` file next to the zip:

```
shasum -a 256 -c ClaudeBudgetBar-<version>.zip.sha256
```

Releases are built by GitHub Actions from the tagged commit, with pinned action versions and read-only permissions for the build job.

## Scope

In scope: how the app handles the token, the build and release workflow, and anything that could run unexpected code on a user's Mac.

Out of scope: changes to Anthropic's endpoint, and the unsigned-app warning macOS shows for apps that are not notarized.
