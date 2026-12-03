/**
 * Require a permitted HTTP status without exposing response bodies or headers.
 * The default 2xx range only confirms HTTP success, not a provider's upload result.
 * @param {Pick<import('../types.js').UPicResponse, 'status'>} response Host-delivered HTTP response.
 * @param {{statuses?: readonly number[], label?: string}} [options] Exact allowed statuses, or all 2xx when omitted. label is a static public service name, never server data or a credential.
 * @returns {void}
 * @throws {Error} For invalid status configuration or an unexpected HTTP status. Only a numeric status and the supplied public label appear in the error.
 */
export declare function expectStatus(response: Pick<import('../types.js').UPicResponse, 'status'>, { statuses, label }?: {
    statuses?: readonly number[];
    label?: string;
}): void;
/**
 * Narrow an untrusted JSON value to an object with unknown fields.
 * This validates only object shape; each plugin must check its own fields and success marker.
 * @param {unknown} value Parsed JSON value, including a nested property.
 * @param {string} [label='Upload service'] Static public label used in errors, never a server-supplied value.
 * @returns {Record<string, unknown>} The original object without cloning, merging or invoking values.
 * @throws {Error} For null, arrays or other non-object values; the rejected value is never reflected.
 */
export declare function jsonObject(value: unknown, label?: string): Record<string, unknown>;
/**
 * Check HTTP status and parse an object response without leaking JSON parser excerpts.
 * No content-type assumption or provider success-field interpretation is made.
 * Arrays, primitives, empty responses and malformed JSON are rejected.
 * @param {import('../types.js').UPicResponse} response Bounded text response from the native host.
 * @param {{statuses?: readonly number[], label?: string}} [options] Same status/public-label contract as expectStatus.
 * @returns {Record<string, unknown>} Parsed object whose fields still require protocol validation.
 * @throws {Error} For HTTP failure, malformed JSON or a non-object response, without including the body.
 */
export declare function jsonResponse(response: import('../types.js').UPicResponse, options?: {
    statuses?: readonly number[];
    label?: string;
}): Record<string, unknown>;
/**
 * Read the raw text body of either an upload response (`body`) or delete response (`bodyText`).
 * @param {import('../types.js').UPicResponse | import('../types.js').UPicDeleteResponse} response Host HTTP response.
 * @returns {string} Unmodified response body text, or an empty string if absent.
 */
export declare function responseBody(response: import('../types.js').UPicResponse | import('../types.js').UPicDeleteResponse): string;
/**
 * Check HTTP status and parse a JSON object from an `object.delete` response (`bodyText` or `body`).
 * @param {import('../types.js').UPicDeleteResponse} response Bounded delete response from the native host.
 * @param {{statuses?: readonly number[], label?: string}} [options] Same status/public-label contract as expectStatus.
 * @returns {Record<string, unknown>} Parsed object whose fields still require protocol validation.
 * @throws {Error} For HTTP failure, malformed JSON or a non-object response, without including the body.
 */
export declare function deleteJSONResponse(response: import('../types.js').UPicDeleteResponse, options?: {
    statuses?: readonly number[];
    label?: string;
}): Record<string, unknown>;
/**
 * Read one header case-insensitively without splitting, trimming or reinterpreting it.
 * A missing header returns undefined; an explicitly empty header remains an empty string.
 * Ambiguous case-variant duplicates are rejected even when their values agree.
 * HTTP libraries may already combine repeated fields: this helper does not undo that combination,
 * parse Set-Cookie, resolve Location URLs, or change network permissions.
 * @param {Pick<import('../types.js').UPicResponse, 'headers'>} response Host response and its string header dictionary.
 * @param {string} name ASCII HTTP field name.
 * @returns {string | undefined} Unchanged field value, or undefined if absent.
 * @throws {Error} For an invalid name, duplicate matching names or control characters in the selected value. Header values are never reflected in errors.
 */
export declare function responseHeader(response: Pick<import('../types.js').UPicResponse, 'headers'>, name: string): string | undefined;
