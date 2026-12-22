# Third-Party Notices

## TOMLKit

- Project: https://github.com/LebJe/TOMLKit
- Version: vendored from commit `a6d921109837a16b9a63f83b32acad3774dfa752` (2025-01-18)
- License: MIT (see `Vendor/TOMLKit/LICENSE`)
- Usage: parsing configuration TOML files (`Vendor/TOMLKit`).
- Note: TOMLKit wraps toml++ (MIT, https://github.com/marzer/tomlplusplus), vendored inside
  `Vendor/TOMLKit/CTOML`.

## OpenTypeless

- Project: OpenTypeless (MIT)
- Usage: the ASR multipart contract, WAV header layout, OpenAI-compatible SSE rules and the
  LLM prompt design in this project were re-derived from OpenTypeless (see `doc/00_plan.md` §12).
  No OpenTypeless code is linked into the binary; prompt text and protocol conventions are
  re-implemented in Swift in `Sources/Core/ASR`, `Sources/Core/LLM` and `Sources/Core/Audio`.
