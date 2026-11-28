# Security

## Release trust model

Release ZIPs are built and published by **GitHub Actions**, not from a developer PC.

- **Workflow:** [`.github/workflows/release.yml`](.github/workflows/release.yml)
- **Trigger:** pushing a `v*` tag, or a manual workflow run with an existing tag
- **Runner:** GitHub-hosted `windows-latest`
- **Build command:** the same `build.ps1` used for local builds
- **Token:** the short-lived `GITHUB_TOKEN`, scoped to `contents: write` only for the release job
- **Checkout:** `actions/checkout` pinned to a commit SHA, with credentials not persisted
- **Release upload:** the preinstalled `gh` CLI, not a third-party release action

Every build log is public under the repository's **Actions** tab. The release notes link the exact workflow run and commit that produced the asset.

This removes the "developer's machine was compromised at upload time" risk. It does **not** make the build trustless: anyone with write access to the repository could still change the workflow or the source. The commit history and workflow runs are the audit trail. Building from source yourself remains the strongest check.

## Verifying a download

Each release includes `CS2Affinity-Setup.zip.sha256`.

On Windows PowerShell:

```powershell
Get-FileHash .\CS2Affinity-Setup.zip -Algorithm SHA256
Get-Content .\CS2Affinity-Setup.zip.sha256
```

The two hashes must match. Compare the result with the checksum on the release page as well, in case the ZIP and checksum file were both replaced.

You can also compare the ZIP with the build log for the linked workflow run, or rebuild it yourself:

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
```

## Supported versions

Only the latest release is supported. Older ZIPs are kept for reference but do not receive fixes.

## Reporting a problem

For non-sensitive bugs and questions, open a GitHub issue:

https://github.com/1stcorazon/cs2-affinity-watcher/issues

For a security issue, avoid posting exploit details publicly. Open a minimal issue asking for a private channel, or use GitHub's **Security** tab to report a vulnerability privately if it is enabled for this repository.
