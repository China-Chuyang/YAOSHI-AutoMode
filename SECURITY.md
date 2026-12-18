# Security Policy

## Scope

This project communicates with a locally installed MECHREVO GCUBridge service. Compatibility and the service authentication mechanism are version-specific.

## Sensitive data

Do not file public issues or commits containing:

- `.pcap` / `.pcapng` captures from TCP port 13688 (MQTT CONNECT packets may contain credentials).
- `GCUBridge.exe`, `GCUService.exe`, `ACPIDriverDll.dll`, other vendor binaries, or extracted strings from them.
- Real `games.json`, `runtime-state.json`, logs, Windows usernames, full local paths, serial numbers, or account data.
- Any device-local MQTT identity provider, client ID, username, password, token, or credential material.

The public source intentionally omits device-specific MQTT credential extraction. A user-supplied provider belongs only under the local `private/` directory, which is ignored by Git. Never publish that provider or credentials in issues, pull requests, screenshots, logs, or packet captures.

## Local service exposure

Some GCUBridge installations listen on all interfaces at TCP port 13688. Do not port-forward this port or expose it to an untrusted network. Prefer restricting inbound access to local-machine traffic with Windows Firewall.

## Reporting

For a suspected vulnerability, contact the repository maintainer privately via GitHub Security Advisories rather than publishing proof-of-concept credentials or packet captures.
