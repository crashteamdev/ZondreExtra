---
name: Workshop · Размеры изображения
description: Check the permitted pixel dimensions of Workshop previews.
include:
  - "tools/build_workshop.py"
---

Review only the pixel geometry of Workshop previews. For otherwise valid
images, collect must accept both 256 by 256 and 512 by 512 pixels and reject
all other dimensions, including rectangular combinations of the two sizes.
Check the effective width and height predicate. Flag only a change to the
accepted set of dimensions. File length is outside this rule.
