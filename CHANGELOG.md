# react-native-passkeys

## 0.5.7

### Patch Changes

- 435fb90: Keep the platform's own error when `create` fails: `nativeFailureOf(error)` gives the iOS NSError (domain, code, localizedDescription, failure reason, underlying chain) or the Android Credential Manager exception (type, class, message, DOM error), with `cancelled` set only for a real user cancel. The rejection's code and message are unchanged. A successful `create` now also returns the provider's `aaguid` and `prfSupported`.
- d11cb48: Keep the platform's own error when `get` fails too: `nativeFailureOf(error)` now also reads a failed `get`, with the same iOS NSError fields (domain, code, description, failure reason, underlying chain) and Android Credential Manager fields as a failed `create`. The rejection's code and message are unchanged. The exported type `NativeCreateFailure` is now `NativeFailure`.

## 0.5.6

### Patch Changes

- 7b1008e: Republish of the stuck-slot cancel: npm accepted 0.5.5's version metadata but its tarball never reached the registry, leaving 0.5.5 uninstallable. No code changes.

## 0.5.5

### Patch Changes

- c2730ed: Add `cancel()`: drops a passkey ceremony iOS started but never answered, freeing the single native slot that otherwise rejects every `get` and `create` with "There is already a pending passkey request" until the app restarts. Android and web keep no such slot and return `false`.

## 0.5.4

### Patch Changes

- 89df1d3: On Android, a `get` no longer opens from a prepared sign-in sheet older than half the request's timeout, so it never hands Google an expired one.

## 0.5.3

### Patch Changes

- de48c11: fix(ios): a security key sign-in now honours the request's `userVerification`, as a passkey sign-in and both registrations already did, instead of falling back to the iOS default.
- fa3fd11: - feat(ios): `get` asks only for passkeys on the device and in iCloud Keychain, so the sheet goes straight to Face ID. It also offers security keys when `get(request, { securityKey: true })` is passed or an `allowCredentials` entry lists a `usb`, `nfc` or `ble` transport.
  - feat(ios): registration responses report `authenticatorAttachment` as `platform` or `cross-platform`.
  - feat(android): `prepareGet(request)` warms the sheet with `prepareGetCredential` on Android 14 and up. The next `get` with the same request opens from it, and any other request falls back to `getCredential`. It resolves `false` on older Android, iOS and the web.

## 0.5.2

### Patch Changes

- 4348917: - fix(ios): the passkey sheet anchors on the key window of the foreground scene, for apps on the scene life cycle that iOS 27 requires. When there is no such window it falls back to the application key window and then the first window, so apps without scenes behave as before.

## 0.5.1

### Patch Changes

- ac0f9db: - fix(android): `signalCurrentUserDetails` rejects its promise on any exception. Before, only two exception types were caught, and any other one thrown by the credential provider was left uncaught in the coroutine, which ends the app.

## 0.5.0

### Minor Changes

- b93dfa7: - feat: `signalCurrentUserDetails` renames the passkeys a credential manager lists for a user, on iOS 26, Android 15 and the web.
  - chore(android): `androidx.credentials` goes from 1.3.0-alpha01 to 1.6.0, which needs `compileSdkVersion` 35 and `minSdkVersion` 23.
  - chore: the package is now `@oportet/passkeys`, forked from `react-native-passkeys` 0.4.2.

## 0.4.2

### Patch Changes

- 052cbc5: - fix(android): call `isSupported()` before passkey creation so unsupported Android devices receive `NotSupportedError` (thanks @ncarthy, #66).

## 0.4.1

### Patch Changes

- 69c1f10: - fix(android): resolve JVM target mismatch on AGP 8+ with Kotlin 2.x by unifying Java and Kotlin toolchains via `kotlin.jvmToolchain(17)` (thanks @friederbluemle, #60).
  - chore: narrow supported Expo SDK range to `>=53.0.0` to match Expo's own support matrix.
  - chore: migrate lint/format tooling from Biome to oxlint + oxfmt.
  - docs(android): document the `get_login_creds` Digital Asset Links requirement for passkeys.

## 0.4.0

### Minor Changes

- Add PRF extension evalByCredential support and credProps extension across all platforms

## New Features

### PRF Extension - evalByCredential

- Add support for per-credential PRF inputs via `evalByCredential` property
- Allows different PRF salt inputs for each credential during authentication
- Implemented across iOS (iOS 18+), Android (API 34+), and Web platforms
- Includes validation that `allowCredentials` is specified when using `evalByCredential` per WebAuthn spec

### credProps Extension

- Add support for credential properties extension on Android and Web
- Returns whether a credential is client-side discoverable (resident key/passkey)
- iOS types included (commented) for future implementation

## Improvements

- Normalize `getPublicKey()` return type to Base64URLString across all platforms for consistency
- Improve type safety for credential responses
- Enhanced error handling and input validation on iOS
- Better documentation across Android and iOS implementations

## Example App

- Add demonstration of evalByCredential usage
- Upgrade Android compile SDK to 36
- Upgrade Expo SDK to 54
- Improve type safety and UI handling
- Add type definitions for @hexagon/base64

## Breaking Changes

- `getPublicKey()` now returns Base64URLString on web instead of ArrayBuffer for cross-platform consistency

## 0.3.2

### Patch Changes

- 7eca9ea: Fix iOS Safari crashing due to largeBlob empty object

  iOS Safari crashes when requesting a largeBlob credential with an empty object
  using the `get()` method.

  This patch passes undefined if the request does not include a largeBlob object.

## 0.3.1

### Minor Changes

- 739b73b: Adds `getPublicKey` method
  Fixes Android support for Expo SDK 51
  Fixes default attestation preference to `none` on iOS

## 0.1.6

### Patch Changes

- update client extension types

## 0.1.5

### Patch Changes

- fix AuthenticatorSelectionCriteria input

## 0.1.4

### Patch Changes

- remove only-allow preinstall

## 0.1.3

### Patch Changes

- update types to extend simplewebauthn

## 0.1.2

### Patch Changes

- 8aab9e3: Initial iOS and web implementation
