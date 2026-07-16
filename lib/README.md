# Custom ALZ library

Layered **over** the official `platform/alz` library (pinned in
`alz_library_metadata.json` → `dependencies[0].ref` — this is where the
platform library version gets bumped during upgrades). Files here override
same-named definitions from the platform library; upstream stays pristine so
upgrades remain clean diffs.

Add org-specific definitions as JSON/YAML files following the
[library conventions](https://github.com/Azure/Azure-Landing-Zones-Library):

| Override | File suffix |
|---|---|
| Archetype (add/remove policies per MG) | `*.alz_archetype_definition.json` |
| Archetype override (patch an existing one) | `*.alz_archetype_override.json` |
| Custom policy definition | `*.alz_policy_definition.json` |
| Custom policy assignment | `*.alz_policy_assignment.json` |
| Custom architecture (MG tree) | `*.alz_architecture_definition.json` |

The core stage consumes this directory via the `alz` provider's
`library_references`; the provider resolves the platform dependency
automatically.
