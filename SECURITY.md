# Security policy

## Scope

This policy covers the public site at [https://rgoswami.me](https://rgoswami.me/), its source repository (`HaoZeke/haozeke.github.io`), static build scripts, Cloudflare Pages functions under `functions/`, and response headers in `static/_headers`.

Third-party platforms and external services stay outside this policy unless this repository integrates them in an unsafe way.

## Reporting a vulnerability

Send vulnerability reports privately through either channel:

- **GitHub Security Advisories:** [https://github.com/HaoZeke/haozeke.github.io/security/advisories/new](https://github.com/HaoZeke/haozeke.github.io/security/advisories/new)
- **Email:** `rgoswami@ieee.org`

Include:

- Affected URL, endpoint, file path, or commit SHA
- Reproduction steps or a minimal working example
- Observed impact and any suggested mitigation

## Disclosure timeline

- Initial acknowledgment within 3 business days
- Triage within 7 business days
- Confirmed vulnerabilities receive fixes on `src`, deploy to Cloudflare Pages, and appear in `CHANGELOG.md` once live

## Supported versions

Security fixes apply to the live site deployed from the `src` branch.
