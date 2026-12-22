---
name: Workshop · Размер файла
description: Enforce the Workshop upload size contract.
include:
  - "tools/build_workshop.py"
---

For the preview that goes into the Workshop package, enforce a maximum of
1,024,000 bytes inclusive. Follow the changed size guard in collect through
to the preview written into the package. If the accepted range changes,
give an exact counterexample, cite the changed code and explain whether the
builder rejects or packages the file. Only assess byte length.
