/** @module validation General input checks with fixed errors that never echo secret values. */
/**
 * Require nonempty text without ASCII controls; suitable for configuration and header values.
 * @param {unknown} value Candidate value.
 * @param {string} label Public field label used in errors, never the value itself.
 * @returns {string} The unchanged validated text.
 * @throws {Error} When text is missing or contains control characters.
 */
export declare function text(value: unknown, label: string): string;
/**
 * Read a nonempty ordinary configuration field, optionally using a default.
 * @param {Pick<import('../types.js').UPicContext, 'config'>} ctx Current task snapshot.
 * @param {string} name Manifest field ID.
 * @param {string} [fallback] Default when the field is absent or empty.
 * @returns {string} Validated configuration text.
 * @throws {Error} When neither value nor default is valid.
 */
export declare function field(ctx: Pick<import('../types.js').UPicContext, 'config'>, name: string, fallback?: string): string;
/**
 * Read a required credential; errors reveal only the field ID.
 * @param {Pick<import('../types.js').UPicContext, 'secrets'>} ctx Current task snapshot.
 * @param {string} name Secret field ID in the manifest.
 * @returns {string} Unchanged credential text.
 * @throws {Error} When missing or unsafe for a request field.
 */
export declare function secret(ctx: Pick<import('../types.js').UPicContext, 'secrets'>, name: string): string;
/**
 * Read an optional credential without converting an absent value to the string "undefined".
 * @param {Pick<import('../types.js').UPicContext, 'secrets'>} ctx Current task snapshot.
 * @param {string} name Secret field ID in the manifest.
 * @returns {string} Validated credential or an empty string.
 * @throws {Error} When a supplied credential contains control characters.
 */
export declare function optionalSecret(ctx: Pick<import('../types.js').UPicContext, 'secrets'>, name: string): string;
/**
 * Read a single-line API credential, ignoring whitespace around pasted values.
 * @param {Pick<import('../types.js').UPicContext, 'secrets'>} ctx Current task snapshot.
 * @param {string} name Secret field ID.
 * @param {boolean} [optional] Allow absent or blank credentials.
 * @returns {string} Trimmed text without internal control characters.
 */
export declare function trimmedSecret(ctx: Pick<import('../types.js').UPicContext, 'secrets'>, name: string, optional?: boolean): string;
/**
 * Validate an ASCII hostname or bracketed IPv6 literal without browser URL APIs.
 * @param {string} host Host without a port.
 * @returns {boolean} Whether the host is supported.
 */
export declare function validHost(host: string): boolean;
/**
 * Preserve an object path exactly while rejecting segments HTTP clients may normalize.
 * @param {string} value Decoded object key or path.
 * @returns {string} Unchanged path, including repeated slashes.
 * @throws {Error} For empty/control-containing paths or standalone dot segments.
 */
export declare function safePath(value: string): string;
/**
 * Validate host-supplied file metadata and task time without accessing file bytes.
 * @param {import('../types.js').UPicContext} ctx Current task snapshot.
 * @returns {void}
 * @throws {Error} For unsafe names, invalid sizes/digests/time, or ambiguous object paths.
 */
export declare function validateFile(ctx: import('../types.js').UPicContext): void;
/**
 * Validate a public result URL without rewriting signed query bytes.
 * This check complements, but never replaces, host URL and network permission checks.
 * @param {unknown} value Candidate HTTP or HTTPS URL from the provider.
 * @returns {string} Unchanged URL.
 * @throws {Error} For non-HTTP(S) URLs, credentials, whitespace/backslashes, invalid Unicode,
 * ports outside 1..65535 or more than 8192 UTF-8 bytes. Signed query bytes remain unchanged.
 */
export declare function resultURL(value: unknown): string;
