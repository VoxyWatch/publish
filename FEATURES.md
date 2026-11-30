# VoxyWatch feature summary

Features shipped as of v5.0.0.

VoxyWatch provides a self-hosted operational workspace for voice networks:

- Passive SIP/RTP/RTCP ingestion through supported capture sources.
- Call search, CDR views, SIP ladder and media evidence.
- Trunk, endpoint and network-health views.
- Internal IP statistics with activity history and explicit evidence coverage.
- Deterministic incident, fraud and Flash Call detection.
- A Tickets workspace for incident history, urgent attention and shared important pins.
- Configurable alerts and operational reports with saved definitions, controlled exports and optional schedules.
- Optional AI assistance, scoped MCP, speech-to-text and audio reconstruction.
- Signed updates and role-based administration.
- A bounded local administrator CLI with dry-run previews and safe JSON output.

Availability depends on the configured capture source and the evidence present
in customer traffic. Optional or Beta capabilities require administrator opt-in.

For V5, [VoxyWatch Node](https://github.com/VoxyWatch/voxywatch-node) installs separately for HEP SIP and CDR synchronization to Matrix over mutual TLS. It does not send recordings; outage retention is bounded. A fresh topology does not carry historical calls, recordings or queued traffic. Check the destination settings and user access before redirecting traffic, and keep the prior system for rollback.
**First upgrade from 4.7.13:** use a scheduled, administrator-run update with verified hashes for both the prior installation artifact and the signed V5 package. The old one-click updater cannot supply the required prior pins. [Support](mailto:support@voxywatch.com) can guide the upgrade without replacing or deleting the existing configuration.

See the [Implemented Feature Reference](IMPLEMENTED_FEATURES.md) for user-facing
availability and the [README](README.md) for installation and configuration
links.
