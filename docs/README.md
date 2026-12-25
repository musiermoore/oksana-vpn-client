# Oksana VPN Client — documentation

Use this index to locate current engineering requirements. Read the relevant documentation before work and update the affected documents when behavior changes. The root [README](../README.md) is for users; [AGENTS.md](../AGENTS.md) is the short working checklist.

| Topic | Document |
| --- | --- |
| Engineering rules, invariants, security and regression priorities | [Project guidelines](project-guidelines.md) |
| Application architecture, APIs, UI, runtime and state | [Architecture](architecture.md) |
| Local setup, builds, debugging and acceptance checks | [Development](development.md) |
| macOS tunnel, privileged helper and packaging | [macOS TUN](macos-tunnel.md) |
| Platform-specific connection blocking | [Kill Switch](kill-switch.md) |
| Android tile, Windows tray, macOS menu bar | [System quick actions](system-quick-actions.md) |
| Update security, versioning and installation behavior | [App updates](app-updates.md) |
| CI, platform releases, tags, download catalog and collaborator access | [Independent platform releases](independent-platform-releases.md) |
| Windows signing setup | [SignPath](signpath-windows.md) |
| SignPath application/privacy/uninstall draft | [SignPath draft](signpath-privacy-uninstall-draft.md) |
| Performance investigation, benchmarks, regression tests and Android APK sizes | [Performance validation](performance-validation.md) |
| Platform-specific release notes | [Releases](releases/) |
| Historical original implementation brief (not current requirements) | [Historical prompt](VPN_DESKTOP_PROMPT.md) |

Keep documentation aligned with actual code and platform capabilities. Record security- or behavior-critical decisions in the relevant technical document, not in the root agent checklist. Keep original license texts and third-party notices in their required distribution locations.
