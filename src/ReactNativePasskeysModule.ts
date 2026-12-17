import { requireNativeModule } from "expo-modules-core";

import { aaguidOf, prfSupportOf, withNativeFailure } from "./creation-details";
import { NotSupportedError } from "./errors";

import type {
	AuthenticationResponseJSON,
	GetOptions,
	PublicKeyCredentialCreationOptionsJSON,
	PublicKeyCredentialRequestOptionsJSON,
	CreationResponse,
} from "./ReactNativePasskeys.types";

// It loads the native module object from the JSI or falls back to
// the bridge module (from NativeModulesProxy) if the remote debugger is on.
const passkeys = requireNativeModule("ReactNativePasskeys");

export default {
	...passkeys,

	async create(request: PublicKeyCredentialCreationOptionsJSON): Promise<CreationResponse | null> {
		if (!this.isSupported()) throw new NotSupportedError();

		let credential;

		try {
			credential = await passkeys.create(request);
		} catch (error) {
			// The rejection keeps its code and message; the platform's own error rides along
			throw withNativeFailure(error, passkeys.lastCreateFailure?.() ?? null);
		}

		return {
			...credential,
			aaguid: aaguidOf(credential.response?.attestationObject),
			prfSupported: prfSupportOf(credential.clientExtensionResults),
			response: {
				...credential.response,
				getPublicKey() {
					return credential.response?.publicKey;
				},
			},
		};
	},

	async get(
		request: PublicKeyCredentialRequestOptionsJSON,
		options: GetOptions | null,
	): Promise<AuthenticationResponseJSON | null> {
		try {
			return await passkeys.get(request, options);
		} catch (error) {
			// As create: the rejection keeps its code and message, the platform's error rides along
			throw withNativeFailure(error, passkeys.lastGetFailure?.() ?? null);
		}
	},
};
