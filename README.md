# Sheprdr

Sheprdr is a planned macOS workspace for Jim's two KDE desktops, his Omarchy desktop, and the Cotal agents he follows. The native design keeps three live sessions in one window. Click a desktop to type, use Command-Shift-Return to zoom it, and use the Mac tile to return to local work. The Mac tile also shows local and unmapped agents. Copying text shares it with the focused guest by default.

**Start with the implementation handoff.** It contains the accepted architecture, controlling build rules, task assignments by model class, and the tests that close each phase. This checkout contains the plan and example configuration. Implementation starts by comparing the intended workflow with the installed Thincast and Moonlight clients. [Implementation handoff](ARCHITECTURE.md) · [Phase and model assignments](ARCHITECTURE.md#phase-and-model-assignments)

The sample names VM100 and VM104 for RDP and VM103 for Sunshine. It uses the Mac's SSH configuration for clipboard transport and the `main` Cotal space for read-only presence. Choose the agent destinations for your own workspace. [Example configuration](config.example.toml)
