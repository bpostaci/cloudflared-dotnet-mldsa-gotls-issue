# Scope and publication hygiene

This repository reports a TLS interoperability problem. It does not claim a remotely exploitable vulnerability, a cryptographic break, or a security fix supplied by this project.

The fixture is for disposable synthetic testing. Keys are generated in memory. Its public certificates, downloads, binaries, raw logs and intermediate build output stay in `.work/` (or `REPRO_WORK_DIR`) and are not part of the publication set. The optional tunnel command exposes only the fixture's static response and uses no account token.

The checked-in evidence is a curated summary, not a copy of the original logs. It omits real hostnames, non-loopback endpoint addresses, user names, personal paths, tunnel URLs and IDs, certificate fingerprints, packet randoms and session identifiers. The reserved name `origin.example.test`, loopback addresses and container-internal paths are generic reproduction values.

The repository owner's public GitHub identity and explicitly chosen Git author metadata are intentional publication metadata. The privacy review concerns private lab and deployment information in the repository contents.

Before publishing changes, review all included files and run:

```bash
node repro/scripts/check-public.mjs
git status --short --ignored
git diff --cached --stat
```

The scanner checks targeted credential/address/path patterns, disallowed generated artifact types, JSON syntax and relative Markdown links. It deliberately does not print matching values. It excludes `.work/` and `.git/`; those directories are not publication evidence. A passing pattern check does not guarantee that every possible identifier has been removed. Do not force-add ignored files or upload an unreviewed archive of the working directory.

Preserve exact error messages when they help diagnosis, but remove request and environment metadata around them. Before submitting the issue draft, verify that its evidence links point to the reviewed public reproduction commit. Refresh those links when the supporting reproduction or evidence changes. No script creates a GitHub repository, pushes a commit, or submits an issue.
