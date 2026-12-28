---
"@oportet/passkeys": patch
---

Keep the platform's own error when `create` fails: `nativeFailureOf(error)` gives the iOS NSError (domain, code, localizedDescription, failure reason, underlying chain) or the Android Credential Manager exception (type, class, message, DOM error), with `cancelled` set only for a real user cancel. The rejection's code and message are unchanged. A successful `create` now also returns the provider's `aaguid` and `prfSupported`.
