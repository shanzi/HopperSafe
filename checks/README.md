# Frozen: do not edit

HopperSafe 0.1.x and 0.2.0 downloaded detection rules from
`https://raw.githubusercontent.com/shanzi/HopperSafe/main/checks/manifest.json`.
Newer versions only run the rules bundled inside the app (source: [`rules/`](../rules)), so nothing
is loaded from the network any more.

This file stays at rules version 5, which those older apps already have, so they report
"up to date" and never fetch another script. Changing it would push scripts to old installs.
