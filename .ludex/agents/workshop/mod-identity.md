---
name: Workshop · Уникальность модов
description: Preserve case-insensitive uniqueness of mod IDs and folder names.
include:
  - "tools/build_workshop.py"
---

Review the duplicate detection in collect. Reject a package if two mods
share a mod ID or folder name after Unicode case folding. Check that both
the lookup and insertion use the same normalized keys. Flag a regression
only if a concrete pair of mods would now slip through or be rejected
incorrectly. Preview image validation is outside this rule.
