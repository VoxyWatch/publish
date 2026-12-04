# VoxyWatch feature summary

Features shipped as of v5.1.12.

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

Availability depends on the capture source, observed traffic and enabled settings.

## Deployment

~~~mermaid
flowchart LR
  subgraph A["All-in-one / Todo en uno"]
    S1["SBC or Capture Agent"] -->|"Configured capture input"| P1["VoxyWatch Portal"]
  end
  subgraph B["Distributed SIP / SIP distribuido"]
    S2["SBC or Capture Agent"] -->|"HEP SIP"| N["VoxyWatch Node"]
    N -->|"CDRs · HTTPS with mutual TLS"| P2["Central Portal / Matrix"]
  end
~~~

[Portal setup](INITIAL_SETUP_CHANNELS.md) · [Node installation, firewall and enrollment](https://github.com/VoxyWatch/voxywatch-node/blob/main/SETUP.md) · [Feature reference](IMPLEMENTED_FEATURES.md)

The Node processes SIP locally and sends CDRs, not recordings. Temporary offline storage is bounded.
Una instalación nueva no traslada el historial. Valida usuarios, configuración y una llamada antes de mover el tráfico; conserva el origen para revertir.
For a first upgrade from 4.7.13, plan a maintenance window and [contact support](mailto:support@voxywatch.com) for the signed upgrade procedure. The old one-click updater cannot pass the required verification values.
