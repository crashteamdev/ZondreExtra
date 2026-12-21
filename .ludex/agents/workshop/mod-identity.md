---
name: Workshop mod identity
description: Keep Workshop package IDs unique.
include:
  - "workshop/package.json"
---

In the package manifest each mod ID must be unique under case-insensitive
comparison. Report new collisions with the two entries that conflict.
