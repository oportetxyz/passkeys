import type { AuthenticationExtensionsClientOutputsJSON } from "./ReactNativePasskeys.types";

/**
 * The native error behind a failed `create` or `get`, as the platform reported it. The promise
 * still rejects with the library's own error (same code and message as before), with this
 * attached: read it with `nativeFailureOf`.
 */
export type NativeFailure =
	| {
			platform: "ios";
			/**
			 * Apple's cancel (ASAuthorizationError.canceled) with no other error underneath, or
			 * only a credential provider's own userCanceled. Anything else is a provider or system
			 * failure, even when Apple reports it as a cancel on top.
			 */
			cancelled: boolean;
			domain: string;
			code: number;
			/** NSError.localizedDescription */
			message: string;
			/** NSError.localizedFailureReason, which a credential provider can set */
			failureReason?: string;
			/** The NSUnderlyingErrorKey chain, outermost first */
			underlying: NativeErrorLink[];
	  }
	| {
			platform: "android";
			/** CreateCredentialCancellationException or GetCredentialCancellationException */
			cancelled: boolean;
			/** CreateCredentialException.type or GetCredentialException.type */
			type: string;
			/** The exception's class name */
			className: string;
			/** The exception's errorMessage */
			message: string | null;
			/** DomError.type, for a Create or GetPublicKeyCredentialDomException */
			domError: string | null;
	  };

export interface NativeErrorLink {
	domain: string;
	code: number;
	message: string;
	failureReason?: string;
}

const NATIVE_FAILURE = "nativeFailure";

/** Attaches the native failure to the rejection, keeping its code, message and class. */
export function withNativeFailure(error: unknown, failure: NativeFailure | null): unknown {
	if (failure && typeof error === "object" && error !== null) {
		Object.defineProperty(error, NATIVE_FAILURE, { value: failure, enumerable: true });
	}

	return error;
}

/** The native error behind a failed `create` or `get`, or null when it never reached the platform. */
export function nativeFailureOf(error: unknown): NativeFailure | null {
	if (typeof error !== "object" || error === null) return null;

	const failure = (error as Record<string, unknown>)[NATIVE_FAILURE];

	return typeof failure === "object" && failure !== null ? (failure as NativeFailure) : null;
}

/**
 * Whether the new passkey supports PRF, from the registration's PRF output: `enabled`, or results
 * returned at creation. Null when the provider returned no PRF output at all (iOS before 18, or a
 * provider that ignored the extension).
 */
export function prfSupportOf(
	extensions: AuthenticationExtensionsClientOutputsJSON | undefined,
): boolean | null {
	const prf = extensions?.prf;

	if (!prf) return null;
	if (typeof prf.enabled === "boolean") return prf.enabled;

	return prf.results?.first ? true : null;
}

/**
 * The provider's AAGUID from the attestation object's authenticator data, as a lowercase UUID.
 * Null when the object cannot be read or carries no attested credential data. Apple's own
 * provider and others that attest with "none" may report all zeroes.
 */
export function aaguidOf(attestationObject: string | undefined): string | null {
	if (!attestationObject) return null;

	try {
		const authData = readAuthData(base64URLToBytes(attestationObject));

		// rpIdHash (32) + flags (1) + signCount (4), then the AAGUID when AT (0x40) is set
		if (!authData || authData.length < 53) return null;
		if (((authData[32] ?? 0) & 0x40) === 0) return null;

		const hex = Array.from(authData.subarray(37, 53), (b) => b.toString(16).padStart(2, "0")).join(
			"",
		);

		return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
	} catch {
		return null;
	}
}

function base64URLToBytes(value: string): Uint8Array {
	const base64 = value.replace(/-/g, "+").replace(/_/g, "/");
	const binary = atob(base64.padEnd(base64.length + ((4 - (base64.length % 4)) % 4), "="));

	return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}

// The attestation object is a CBOR map of fmt, attStmt and authData. Only its top level is read;
// every other item is skipped by length, so any attestation format works.
function readAuthData(bytes: Uint8Array): Uint8Array | null {
	let offset = 0;

	const head = (): { major: number; length: number } => {
		const initial = bytes[offset++];

		if (initial === undefined) throw new RangeError("CBOR ended early");

		const major = initial >> 5;
		const info = initial & 0x1f;

		if (info < 24) return { major, length: info };

		const size = info === 24 ? 1 : info === 25 ? 2 : info === 26 ? 4 : info === 27 ? 8 : 0;

		if (size === 0) throw new RangeError("Indefinite or reserved CBOR length");

		let length = 0;

		for (let i = 0; i < size; i++) {
			const byte = bytes[offset++];

			if (byte === undefined) throw new RangeError("CBOR ended early");
			length = length * 256 + byte;
		}

		return { major, length };
	};

	const skip = (): void => {
		const { major, length } = head();

		if (major === 2 || major === 3) offset += length;
		else if (major === 4) for (let i = 0; i < length; i++) skip();
		else if (major === 5) for (let i = 0; i < length * 2; i++) skip();
		else if (major === 6) skip();
	};

	const top = head();

	if (top.major !== 5) return null;

	for (let i = 0; i < top.length; i++) {
		const key = head();

		if (key.major !== 3) throw new RangeError("Non-text attestation key");

		const name = String.fromCharCode(...bytes.subarray(offset, offset + key.length));
		offset += key.length;

		if (name !== "authData") {
			skip();
			continue;
		}

		const value = head();

		if (value.major !== 2) return null;

		return bytes.subarray(offset, offset + value.length);
	}

	return null;
}
