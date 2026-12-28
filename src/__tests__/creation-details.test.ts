import { aaguidOf, nativeFailureOf, prfSupportOf, withNativeFailure } from "../creation-details";

// Minimal CBOR writer for the attestation object's shapes.
const head = (major: number, length: number): number[] =>
	length < 24
		? [(major << 5) | length]
		: length < 256
			? [(major << 5) | 24, length]
			: [(major << 5) | 25, length >> 8, length & 0xff];
const text = (s: string) => [...head(3, s.length), ...Array.from(s, (c) => c.charCodeAt(0))];
const bytes = (b: number[]) => [...head(2, b.length), ...b];

// Dashlane's AAGUID, as listed in the passkey provider AAGUID registry.
const DASHLANE = "531126d6-e717-415c-9320-3d9aa6981239";
const aaguidBytes = (uuid: string) =>
	uuid
		.replace(/-/g, "")
		.match(/../g)!
		.map((h) => parseInt(h, 16));

function authData(flags: number, aaguid = DASHLANE): number[] {
	const rpIdHash = new Array(32).fill(7);
	const signCount = [0, 0, 0, 0];
	const attested = flags & 0x40 ? [...aaguidBytes(aaguid), 0, 2, 9, 9] : [];

	return [...rpIdHash, flags, ...signCount, ...attested];
}

function attestation(entries: number[][]): string {
	const cbor = Uint8Array.from([...head(5, entries.length / 2), ...entries.flat()]);

	return btoa(String.fromCharCode(...cbor))
		.replace(/\+/g, "-")
		.replace(/\//g, "_")
		.replace(/=+$/, "");
}

describe("aaguidOf", () => {
	it("reads the AAGUID from a none attestation", () => {
		const object = attestation([
			text("fmt"),
			text("none"),
			text("attStmt"),
			head(5, 0),
			text("authData"),
			bytes(authData(0x45)),
		]);

		expect(aaguidOf(object)).toBe(DASHLANE);
	});

	it("skips a packed statement with a certificate chain before authData", () => {
		const attStmt = [
			...head(5, 3),
			...text("alg"),
			...head(1, 6), // -7
			...text("sig"),
			...bytes([1, 2, 3]),
			...text("x5c"),
			...head(4, 2),
			...bytes(new Array(300).fill(4)),
			...bytes([5, 6]),
		];
		const object = attestation([
			text("fmt"),
			text("packed"),
			text("attStmt"),
			attStmt,
			text("authData"),
			bytes(authData(0x45)),
		]);

		expect(aaguidOf(object)).toBe(DASHLANE);
	});

	it("is null without attested credential data, or for something that is not an attestation", () => {
		const noAt = attestation([
			text("fmt"),
			text("none"),
			text("attStmt"),
			head(5, 0),
			text("authData"),
			bytes(authData(0x05)),
		]);

		expect(aaguidOf(noAt)).toBeNull();
		expect(aaguidOf("not-cbor")).toBeNull();
		expect(aaguidOf(undefined)).toBeNull();
	});
});

describe("prfSupportOf", () => {
	it("reads enabled, then results, and is null with no PRF output", () => {
		expect(prfSupportOf({ prf: { enabled: false } })).toBe(false);
		expect(prfSupportOf({ prf: { enabled: true } })).toBe(true);
		expect(prfSupportOf({ prf: { results: { first: "AQ" } } })).toBe(true);
		expect(prfSupportOf({ prf: {} })).toBeNull();
		expect(prfSupportOf({})).toBeNull();
		expect(prfSupportOf(undefined)).toBeNull();
	});
});

describe("withNativeFailure", () => {
	it("attaches the platform's error and keeps the rejection's code and message", () => {
		const rejection = Object.assign(new Error("UserCancelledException: User cancelled"), {
			code: "ERR_USER_CANCELLED",
		});
		const failure = {
			platform: "ios" as const,
			cancelled: false,
			domain: "com.apple.AuthenticationServices.AuthorizationError",
			code: 1001,
			message: "The operation couldn't be completed.",
			underlying: [{ domain: "ASExtensionErrorDomain", code: 0, message: "Failed" }],
		};

		const thrown = withNativeFailure(rejection, failure);

		expect(thrown).toBe(rejection);
		expect(rejection.code).toBe("ERR_USER_CANCELLED");
		expect(rejection.message).toBe("UserCancelledException: User cancelled");
		expect(nativeFailureOf(thrown)).toEqual(failure);
	});

	it("attaches nothing when the platform reported nothing", () => {
		const rejection = new Error("There is already a pending passkey request");

		expect(nativeFailureOf(withNativeFailure(rejection, null))).toBeNull();
		expect(nativeFailureOf("a string")).toBeNull();
	});
});
