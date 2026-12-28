---
"@oportet/passkeys": patch
---

Keep the platform's own error when `get` fails too: `nativeFailureOf(error)` now also reads a failed `get`, with the same iOS NSError fields (domain, code, description, failure reason, underlying chain) and Android Credential Manager fields as a failed `create`. The rejection's code and message are unchanged. The exported type `NativeCreateFailure` is now `NativeFailure`.
