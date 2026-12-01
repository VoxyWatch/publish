<div align="center">

<img src="assets/voxywatch-wordmark.png" alt="VoxyWatch" width="520">

</div>

**Voice-network observability, under your control.** VoxyWatch is self-hosted for call evidence, CDRs, statistics, incidents, reports and permitted media analysis. It never configures or controls your SBC; AI is optional.

## Install and verify your first call

Start with the [six-step installation guide](https://github.com/VoxyWatch/publish/blob/main/INITIAL_SETUP_CHANNELS.md): check the server, choose capture, install, configure, verify a test call and prepare for daily operation.
Open the HTTPS address printed by the installer. See [HTTPS configuration](HTTPS_CONFIGURATION.md) for hostname and certificate trust.

**Initial credentials:** `admin` / `voxywatch` on fresh installations. Change the password at first sign-in. Updates preserve existing accounts and passwords. Restrict portal access to your management network.

## Choose a deployment / Elige cómo instalar

- **Single site / Un sitio:** [install the Portal](INITIAL_SETUP_CHANNELS.md) and configure its capture source.
- **Remote SIP sites / Sitios SIP remotos:** keep one central Portal (Matrix) and add a [VoxyWatch Node](https://github.com/VoxyWatch/voxywatch-node) for capture and local processing.
- **Packet forwarding / Reenvío de paquetes:** use the [Capture Agent](https://github.com/VoxyWatch/voxywatch-probe) to export traffic from a mirror or host. It is not a Node or a Portal.

[Deployment diagrams / Diagramas de despliegue](FEATURES.md#deployment)

## Capture sources

- **HEP:** signaling and exported RTP/RTCP; signaling alone does not provide audio.
- **SIPREC:** supplied recording metadata/media, not the original SIP exchange or original-call ASR/NER/PDD.
- **Sniffer:** a mirrored interface; visible packets only, not automatic decryption.

Configure **Settings → Capture Sources** and your sender/mirror, then verify a test call.

## Operator guides

- [First installation and setup](INITIAL_SETUP_CHANNELS.md)
- [Platform and capture validation](PLATFORM_AND_CAPTURE_VALIDATION.md)
- [SIPREC validation](PLATFORM_AND_CAPTURE_VALIDATION.md#siprec-validation)
- [Passive Mirror Capture](PASSIVE_MIRROR_CAPTURE.md)
- [HTTPS access](HTTPS_CONFIGURATION.md) and [local CLI](CLI_REFERENCE.md)
- [API](API_REFERENCE.md) and [MCP connection](MCP_SERVER.md)
- [LLM credentials](AI_CREDENTIALS.md)
- [Reports](REPORTS.md) and [available features](FEATURES.md)

AI, MCP, recording and transcription require administrator configuration and permission to process the selected data. Review privacy before enabling external providers. Updates are administrator-initiated and verify signed releases.

## Local media control commands / Comandos de control local de medios

**EN:** `sudo voxywatch cluster local prepare|activate|status|abort` send administrator requests to the local portal ([CLI](CLI_REFERENCE.md#cluster-local)). Without a media controller it answers "unavailable"; `reconciling`/`unknown` is not activation. No automatic retry or abort.

**ES:** Los mismos comandos envían solicitudes administrativas al portal local ([CLI](CLI_REFERENCE.md#cluster-local)). Sin controlador de medios responde "no disponible"; `reconciling`/`unknown` no es activación. No hay reintentos ni cancelación automática.

Support: [support@voxywatch.com](mailto:support@voxywatch.com) ·
[WhatsApp +52 55 9221 7665](https://wa.me/525592217665) ·
[Plans and trial licenses](https://voxywatch.com/pricing/)
