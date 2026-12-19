/** Hook ABI 1, used by manifest protocols 1 and 2. JSON values cross the native/JavaScript boundary. */

/** Native additions explicitly enforced by manifest protocol 2; these grant no permissions. */
export type UPicRuntimeCapability = 'crypto.sha384' | 'crypto.sha512' | 'crypto.randombytes' | 'crypto.hkdf.sha256' | 'crypto.rsa.pkcs1v15.sha256' | 'crypto.aes.gcm' | 'crypto.chacha20poly1305' | 'crypto.bytes' | 'config.multiline' | 'config.presets' | 'crypto.ecdsa.p256.sha256' | 'crypto.pbkdf2.sha256' | 'upload.naming' | 'metadata.localization' | 'object.delete' | 'upload.steps';

/** Service-controlled naming, a client-chosen basename, or a complete decoded object key. */
export type UPicFileSaveCapability = 'serverAssigned' | 'filename' | 'objectKey';

/** Digest algorithms provided by the native bridge; not a provider authentication scheme. */
export type UPicDigestAlgorithm = 'sha512' | 'sha384' | 'sha256' | 'sha1' | 'md5';
/** Encodings accepted for digest/HMAC output. */
export type UPicDigestEncoding = 'hex' | 'base64';
/** How the HMAC bridge interprets key text before signing. */
export type UPicKeyEncoding = 'utf8' | 'hex' | 'base64';
/** Byte-preserving SDK conversions and output encodings for the object-shaped native primitives. */
export type UPicByteEncoding = 'hex' | 'base64' | 'base64url';

/** Strict UTF-8 decoding of at most 32768 encoded bytes; preserves BOM and whitespace. */
export interface UPicDecodeUTF8Options {
  /** Explicit source representation. Standard Base64 requires padding. */
  encoding: UPicByteEncoding;
}

/** Explicitly encoded in-memory bytes; never a path or file reference. */
export interface UPicCryptoInput {
  /** Text or encoded bytes, subject to each primitive's decoded-byte limit (32768 for HKDF/AEAD metadata). */
  value: string;
  /** No inference: UTF-8 text, whole-octet hex, canonical padded Base64, or canonical padded/unpadded Base64URL. */
  encoding: 'utf8' | UPicByteEncoding;
}
/** Exact-byte metadata digest; requires protocol 2 capability crypto.bytes. */
export interface UPicDigestBytesOptions {
  /** Explicit lowercase algorithm. SHA-1/MD5 are for protocol compatibility, not new security designs. */
  algorithm: UPicDigestAlgorithm;
  /** At most 32768 decoded bytes. Empty bytes are valid; never a file reference. */
  data: UPicCryptoInput;
  /** Default lowercase hex; Base64 is padded, Base64URL is unpadded. */
  encoding?: UPicByteEncoding;
}
/** HMAC over exact metadata bytes; requires protocol 2 capability crypto.bytes. */
export interface UPicHMACBytesOptions {
  /** Explicit lowercase algorithm; capability crypto.bytes includes all five algorithms. */
  algorithm: UPicDigestAlgorithm;
  /** At most 32768 decoded bytes. An empty key is allowed, but does not provide security. */
  key: UPicCryptoInput;
  /** At most 32768 decoded bytes; may be empty or contain arbitrary non-UTF-8 bytes. */
  message: UPicCryptoInput;
  /** Default lowercase hex; Base64 is padded, Base64URL is unpadded. */
  encoding?: UPicByteEncoding;
}
/** Secure random-byte options; native errors never fall back to a predictable source. */
export interface UPicRandomBytesOptions {
  /** Integer byte count 1..1024, default 16. */
  length?: number;
  /** Default hex; Base64 is padded and Base64URL is unpadded. */
  encoding?: UPicByteEncoding;
}
/** RFC 5869 extract-and-expand options; not a password-hardening mechanism. */
export interface UPicHKDFSHA256Options {
  /** Input key material with explicit encoding. Entropy remains the caller's responsibility. */
  inputKeyMaterial: UPicCryptoInput;
  /** Optional public salt, empty by default as defined by RFC 5869. */
  salt?: UPicCryptoInput;
  /** Optional protocol/application context, empty by default. */
  info?: UPicCryptoInput;
  /** Integer byte count 1..8160 (255 SHA-256 blocks), default 32. */
  length?: number;
  /** Default hex; Base64 is padded and Base64URL is unpadded. */
  encoding?: UPicByteEncoding;
}

/** Fixed PBKDF2-HMAC-SHA256 with an explicit work budget; not an authentication protocol. */
export interface UPicPBKDF2SHA256Options {
  /** Exact password bytes, at most 32768. UTF-8 text is not trimmed or Unicode-normalized. */
  password: UPicCryptoInput;
  /** Required protocol salt, at most 32768 bytes. Empty salt is supported for interoperability, not recommended for new designs. */
  salt: UPicCryptoInput;
  /** Required integer 1..1000000. No default or silent reduction; low counts are not a security recommendation. */
  iterations: number;
  /** Integer 1..64, default 32. iterations * ceil(length/32) must be <= 1000000. */
  length?: number;
  /** Default lowercase hex; Base64 is padded, Base64URL unpadded. */
  encoding?: UPicByteEncoding;
}

/** Bounded, fixed-algorithm RSA signing; no token or service protocol is implied. */
export interface UPicRSASignOptions {
  /** One canonical PEM document: unencrypted PKCS#1 or PKCS#8 v0, RSA 2048..4096 bits; at most 16384 ASCII bytes. */
  privateKeyPEM: string;
  /** UTF-8 metadata, at most 32768 bytes. Empty text, Unicode and NUL are preserved. */
  message: string;
  /** Default padded Base64; Base64URL is unpadded and hex is lowercase. */
  encoding?: UPicByteEncoding;
}

/** ASN.1 DER sequence of r/s, or exactly 64 bytes of big-endian r || s. Independent of Base64/hex encoding. */
export type UPicECDSASignatureFormat = 'der' | 'p1363';
/** Fixed P-256/SHA-256 signing; no service canonicalization, prehash option or token construction. */
export interface UPicECDSAP256SignOptions {
  /** Single canonical unencrypted SEC1 v1 or PKCS#8 v0 PEM with named P-256, at most 16384 ASCII bytes. */
  privateKeyPEM: string;
  /** Original UTF-8 metadata, at most 32768 bytes; empty, NUL and Unicode are preserved. */
  message: string;
  /** Required signature byte representation, unrelated to the outer encoding. */
  signatureFormat: UPicECDSASignatureFormat;
  /** Default padded Base64; Base64URL is unpadded and hex is lowercase. */
  encoding?: UPicByteEncoding;
}
/** Fixed P-256/SHA-256 verification; malformed structures throw, authentication mismatch returns false. */
export interface UPicECDSAP256VerifyOptions {
  /** Single canonical SPKI PUBLIC KEY PEM, named P-256, uncompressed point; at most 16384 ASCII bytes. */
  publicKeyPEM: string;
  /** Exact original UTF-8 metadata, at most 32768 bytes. */
  message: string;
  /** Encoded DER (8..72 bytes) or P1363 (64 bytes), with r/s in 1..n-1. */
  signature: string;
  /** Required DER/P1363 representation; never guessed from encoding or content. */
  signatureFormat: UPicECDSASignatureFormat;
  /** Required outer byte encoding; same canonical rules as the other metadata primitives. */
  encoding: UPicByteEncoding;
}

/** Separate authenticated-encryption fields; no implicit concatenation or algorithm guessing. */
export interface UPicAEADBox {
  /** Exactly 12 decoded bytes. Nonce reuse under the same key is unsafe. */
  nonce: string;
  /** Ciphertext, at most 32768 decoded bytes; may be empty. */
  ciphertext: string;
  /** Exactly 16 decoded bytes; truncated tags are not accepted. */
  tag: string;
  /** Common explicit encoding of nonce, ciphertext and tag. */
  encoding: UPicByteEncoding;
}
/** Native AEAD metadata encryption options; no file bytes or persistent key handles. */
export interface UPicAEADSealOptions {
  /** AES-GCM: 16/24/32 bytes; ChaCha20-Poly1305: 32 bytes. No implicit password derivation. */
  key: UPicCryptoInput;
  /** Explicit plaintext bytes, at most 32768. Empty bytes are supported. */
  plaintext: UPicCryptoInput;
  /** Optional explicit 12-byte nonce; default is host-generated secure randomness. Never reuse with the same key. */
  nonce?: UPicCryptoInput;
  /** Additional authenticated data, at most 32768 bytes; defaults to empty bytes. Not encrypted or returned in the box. */
  aad?: UPicCryptoInput;
  /** Encoding of all output box fields, default padded Base64. */
  encoding?: UPicByteEncoding;
}
/** Native AEAD metadata decryption options. Authentication failure returns no plaintext. */
export interface UPicAEADOpenOptions {
  /** Same key bytes used for encryption, with an explicit input encoding. */
  key: UPicCryptoInput;
  /** Complete encoded nonce, ciphertext and tag. The chosen open function fixes the algorithm. */
  box: UPicAEADBox;
  /** Original additional authenticated bytes, at most 32768; defaults to empty bytes. */
  aad?: UPicCryptoInput;
  /** Authenticated plaintext output encoding, default padded Base64; UTF-8 decoding is not implicit. */
  encoding?: UPicByteEncoding;
}

/** Native configuration field described by a plugin manifest. */
export interface UPicPluginField {
  /** Stable field ID used in ctx.config or ctx.secrets. */
  id: string;
  /** User-visible native form label. */
  label: string;
  /** Secret fields are delivered exclusively in ctx.secrets. */
  type: 'text' | 'secret' | 'choice' | 'toggle';
  /** Whether the configuration must provide a value. Always explicit in JSON. */
  required: boolean;
  /** Optional native text-field placeholder. */
  placeholder?: string;
  /** Initial string value; toggle values are also represented as strings. */
  defaultValue?: string;
  /** Concise user-facing configuration help. */
  help?: string;
  /** Permitted values and labels for a choice field, or editable preset suggestions for a text field (requires config.presets). */
  options?: { value: string; label: string }[];
  /** Presentation hint for a secret field: readable access/account ID versus masked key/token. */
  credentialRole?: 'identifier' | 'secret';
  /**
   * Use the native multiline editor for text/secret fields only. True requires
   * sdkVersion 2 and requiredCapabilities containing config.multiline. Omitted
   * or false retains single-line behavior. Both text and secret multiline values
   * preserve whitespace/line endings; this does not change secret classification.
   */
  multiline?: boolean;
}

/** Virtual input part used by a declarative endpoint composer (not persisted separately). */
export interface UPicPluginEndpointComposerPart {
  id: string;
  label: string;
  placeholder?: string;
  defaultValue?: string;
  help?: string;
  options?: { value: string; label: string }[];
  pattern?: 'bucket' | 'region' | 'url';
  forbidPath?: boolean;
}

/** Conditional HTTP or HTTPS template override matched by exact value or prefix. */
export interface UPicPluginEndpointComposerTemplateRule {
  field: string;
  equals?: string;
  prefix?: string;
  template: string;
}

/** Declarative endpoint builder for composing an endpointField without weakening PluginNetworkPolicy. */
export interface UPicPluginEndpointComposer {
  targetField: string;
  mode: 'appendPath' | 'template';
  template?: string;
  templateRules?: UPicPluginEndpointComposerTemplateRule[];
  parts?: UPicPluginEndpointComposerPart[];
}

/** Per-field presentation, default, or editable-option override inside a plugin preset. */
export interface UPicPluginPresetFieldOverride {
  label?: string;
  placeholder?: string;
  help?: string;
  defaultValue?: string;
  options?: { value: string; label: string }[];
  hiddenWhenDefault?: boolean;
}

/** Declarative service variant owned by a protocol plugin (requires sdkVersion 2 and config.presets). */
export interface UPicPluginPreset {
  id: string;
  name: string;
  subtitle?: string;
  brand?: string;
  matchHostSuffixes?: string[];
  matchHostContains?: string[];
  fieldOverrides?: Record<string, UPicPluginPresetFieldOverride>;
  endpointComposer?: UPicPluginEndpointComposer;
}

/** Installable plugin metadata; ordinary JSON with explicit non-optional fields. */
export interface UPicPluginManifest {
  /** Stable reverse-DNS plugin identity. */
  id: string;
  /** User-visible service name. */
  name: string;
  /** Strict major.minor.patch; no prerelease or leading zeroes. Independent of App/SDK releases. */
  version: string;
  /** Manifest protocol, not npm/App version. 2 enforces requirements and retains 1's hook/JSON interface; old hosts reject 2. */
  sdkVersion: 1 | 2;
  /** Optional distinct native requirements (maximum 32), requiring sdkVersion 2 when nonempty. Unknown names are rejected; each name has its documented primitive contract. */
  requiredCapabilities?: UPicRuntimeCapability[];
  /**
   * Omitted/null means serverAssigned. filename honors ctx.file.name but no folder;
   * objectKey honors ctx.objectKey including its folder. Either client-controlled
   * mode requires sdkVersion 2 and requiredCapabilities containing upload.naming.
   * It does not grant file access or guarantee control of the service's public URL.
   */
  fileSaveCapability?: UPicFileSaveCapability;
  /**
   * Language of the inline default display text, such as en or zh-Hans. Optional
   * for legacy manifests; required when localizations declares any catalogs.
   * It need not have a catalog because inline manifest text is always the fallback.
   */
  defaultLocale?: string;
  /**
   * Up to 16 distinct locale codes mapped to safe, distinct locales/*.json files.
   * Nonempty declarations require sdkVersion 2 and metadata.localization. Each
   * flat UTF-8 JSON catalog may override plugin.name/description, field label/help/
   * placeholder and existing choice labels. Missing keys retain inline defaults.
   * Text is literal, never a format string; no identities or configuration values
   * are translated. Catalog files are validated and included in the package ZIP.
   */
  localizations?: Record<string, string>;
  /** User-visible publisher. */
  publisher: string;
  /** Short description of capabilities. */
  description: string;
  /** Root-relative standalone JavaScript entry; generated packages use plugin.js. */
  entry: string;
  /** Optional HTTPS project/documentation URL. */
  homepage?: string;
  /** Optional HTTPS update metadata endpoint returning plain UPicPluginUpdateOffer JSON. */
  updateURL?: string;
  /** Permitted HTTPS hostname patterns on port 443; wildcard suffixes exclude their root hostname. */
  allowedHosts: string[];
  /** Ordinary text field IDs whose HTTP or HTTPS origins may receive requests. */
  endpointFields: string[];
  /** Declarative native configuration form. */
  fields: UPicPluginField[];
  /** Optional plugin-declared service variants; requires sdkVersion 2 and config.presets. */
  presets?: UPicPluginPreset[];
  /** Optional plugin-level endpoint composer; requires sdkVersion 2 and config.presets. */
  endpointComposer?: UPicPluginEndpointComposer;
}

/** Plain HTTPS update metadata for one immutable package version. */
export interface UPicPluginUpdateOffer {
  /** Plugin ID matching the installed plugin and downloaded archive. */
  id: string;
  /** Strict version of the offered archive. */
  version: string;
  /** HTTPS download URL (such as GitHub Releases or R2/CDN); downloaded bytes must match sha256. */
  packageURL: string;
  /** Lowercase SHA-256 of the exact downloadable ZIP bytes. */
  sha256: string;
}

/** Metadata for exact staged upload bytes; no local URL/path or byte-read capability. */
export interface UPicFileInfo {
  /** Rendered upload basename, with the processed file's actual extension; may contain Unicode. Original display name stays in host job/history. */
  name: string;
  /** Exact byte count, a nonnegative safe integer. */
  size: number;
  /** MIME type used for the upload. */
  mimeType: string;
  /** Lowercase SHA-256 hex streamed by the host over the upload bytes. */
  sha256: string;
  /** Lowercase MD5 hex streamed by the host over the same bytes. */
  md5: string;
}

/** Result of one host-mediated `upload.steps` preparation request delivered to the next prepareUpload turn. */
export interface UPicStepContext {
  /** 1-based step index of the completed preparation request. */
  index: number;
  /** Optional opaque UTF-8 state string returned alongside the previous nextRequest (max 65536 bytes). */
  state?: string;
  /** Bounded HTTP response returned by the host for the previous nextRequest. */
  response: UPicResponse;
}

/** Immutable task input; hooks can run in different fresh JavaScript instances. */
export interface UPicContext {
  /** Ordinary manifest configuration values; supplied values are strings, optional keys may be absent. */
  config: Record<string, string | undefined>;
  /** Only this destination's declared secret values; optional keys may be absent. Never log or include in results. */
  secrets: Record<string, string | undefined>;
  /** Host-computed file metadata. */
  file: UPicFileInfo;
  /** Decoded object key fixed by the host when the task is enqueued; encode it once for the service protocol, never expand templates here. */
  objectKey: string;
  /** ISO 8601 task timestamp provided by the host. */
  timestamp: string;
  /** Task clock in Unix seconds; use instead of Date.now() for deterministic signing. */
  nowSeconds: number;
  /** Present on subsequent prepareUpload turns after a host-mediated `upload.steps` HTTP request. */
  step?: UPicStepContext;
}

/** One bounded host-mediated preparation HTTP request (requires protocol 2 capability upload.steps). */
export interface UPicStepRequest {
  /** Permitted preparation method. */
  method: 'GET' | 'POST' | 'PUT' | 'PATCH';
  /** Absolute permitted HTTP or HTTPS destination; native host revalidates authorization. */
  url: string;
  /** Explicit request headers. */
  headers: Record<string, string>;
  /** Optional UTF-8 request body (at most 262144 bytes). */
  body?: string;
}

/** Intermediate preparation result requesting one bounded host HTTP step before the final upload transfer. */
export interface UPicPreparedStep {
  /** Bounded HTTP request executed by the native host with redirects disabled. */
  nextRequest: UPicStepRequest;
  /** Optional opaque UTF-8 state string echoed back on ctx.step.state in the next turn (max 65536 bytes). */
  state?: string;
}

/** Optional pre-upload setup request executed before the main transfer (for example WebDAV MKCOL). */
export interface UPicPreflightRequest {
  /** Permitted preflight method. */
  method: 'MKCOL';
  /** Absolute permitted HTTP or HTTPS destination; native host revalidates authorization. */
  url: string;
  /** Explicit request headers. */
  headers: Record<string, string>;
}

/** One native HTTP transfer. Requests containing credentials are sensitive checkpoints. */
export interface UPicPreparedUpload {
  /** Absolute permitted HTTP or HTTPS destination; native host revalidates authorization. */
  url: string;
  /** Transfer method supported by ABI 1. */
  method: 'POST' | 'PUT' | 'PATCH';
  /** Explicit headers. The host owns multipart Content-Type/boundary and transport headers. */
  headers: Record<string, string>;
  /** Raw file body, host-streamed multipart form, or host-encoded JSON object with Base64 file field; plugins never open paths. */
  body:
    | { kind: 'file' }
    | { kind: 'multipart'; fields: Record<string, string>; fileField: string }
    | { kind: 'json-base64'; fields: Record<string, string>; fileField: string };
  /** Safe to retry the same bytes/key; does not guarantee no extra bucket versions. */
  idempotent: boolean;
  /** Latest Unix second to start a new transfer; expired requests must be re-prepared. */
  expiresAt?: number;
  /** Optional planned public URL; finishUpload must still validate provider success. */
  resultURL?: string;
  /** Optional ordered preflight requests (maximum 16, e.g. WebDAV MKCOL) executed before the upload. */
  preflight?: UPicPreflightRequest[];
}

/** Bounded response delivered by the host after its transfer completes. */
export interface UPicResponse {
  /** Numeric HTTP response status. */
  status: number;
  /** Response header dictionary. */
  headers: Record<string, string>;
  /** Text response body; provider-controlled, potentially containing secrets. Never echo it in errors. */
  body: string;
}

/** Confirmed upload result suitable for history; do not include tokens or deletion credentials. */
export interface UPicResult {
  /** Validated public HTTP or HTTPS URL. */
  url: string;
  /** Optional non-secret object/file ID; never an anonymous deletion token. */
  remoteID?: string;
}

/** Completion input including the original persisted request, even during recovery. */
export interface UPicFinishContext extends UPicContext {
  /** Original prepared request; do not recreate signatures during response recovery. */
  prepared: UPicPreparedUpload;
  /** Completed native response to interpret according to this plugin's protocol. */
  response: UPicResponse;
}

/**
 * Prepare one synchronous JSON request (or an intermediate `upload.steps` request when declared).
 * No I/O, promises, mutable cross-hook state or file access.
 * @param ctx Immutable host task snapshot.
 * @returns Request plan executed and persisted by the host, or an intermediate `upload.steps` request.
 * @throws A fixed, safe user-facing Error when configuration cannot produce a request.
 */
export type UPicPrepareUpload = (ctx: UPicContext) => UPicPreparedUpload | UPicPreparedStep;
/**
 * Interpret the response synchronously; this may run in a fresh VM after process restart.
 * @param ctx Original context, request and received response.
 * @returns Confirmed public result.
 * @throws A fixed error if the service did not confirm success; never expose its raw body.
 */
export type UPicFinishUpload = (ctx: UPicFinishContext) => UPicResult;

/** Persisted upload record metadata delivered to optional object.delete hooks. */
export interface UPicDeleteRecord {
  /** Decoded remote object key (used by object-storage, GitHub, and WebDAV providers). */
  remoteKey?: string;
  /** Optional non-secret remote object/file ID (for example Git blob SHA or Lsky image key). */
  remoteID?: string;
  /** Public HTTP or HTTPS URL recorded when the upload succeeded. */
  url: string;
  /** Display filename of the uploaded record. */
  filename: string;
}

/** Immutable task input passed to prepareDelete(ctx). Requires protocol 2 capability object.delete. */
export interface UPicDeleteContext {
  /** Ordinary manifest configuration values; supplied values are strings, optional keys may be absent. */
  config: Record<string, string | undefined>;
  /** Only this destination's declared secret values; optional keys may be absent. Never log or include in results. */
  secrets: Record<string, string | undefined>;
  /** Metadata identifying the previously uploaded object to delete. */
  record: UPicDeleteRecord;
  /** Optional ISO 8601 UTC task timestamp supplied by the host. */
  timestamp?: string;
  /** Optional task clock in Unix seconds for deterministic signing. */
  nowSeconds?: number;
}

/** One native HTTP remote-delete request produced by prepareDelete(ctx). */
export interface UPicPreparedDelete {
  /** Permitted HTTP method for remote deletion (DELETE, or POST for RPC-style delete APIs such as Qiniu RS). */
  method: 'DELETE' | 'POST';
  /** Absolute permitted HTTP or HTTPS destination; native host revalidates authorization. */
  url: string;
  /** Explicit request headers. */
  headers: Record<string, string>;
  /** Optional UTF-8 request body (for example GitHub Contents API DELETE JSON payload). */
  body?: string;
}

/** Bounded HTTP response delivered to finishDelete(ctx). */
export interface UPicDeleteResponse {
  /** Numeric HTTP response status. */
  status: number;
  /** Response header dictionary. */
  headers: Record<string, string>;
  /** Text response body; provider-controlled, potentially containing secrets. Never echo it in errors. */
  bodyText: string;
  /** Optional alias matching UPicResponse.body when provided by a host. */
  body?: string;
}

/** Completion input passed to finishDelete(ctx). */
export interface UPicFinishDeleteContext extends UPicDeleteContext {
  /** Optional prepared delete request returned by prepareDelete(ctx). */
  prepared?: UPicPreparedDelete;
  /** Completed native delete response to interpret according to this plugin's protocol. */
  response: UPicDeleteResponse;
}

/** Confirmed remote-delete outcome. Failures must throw an Error instead of returning false. */
export interface UPicDeleteResult {
  /** Always true when the provider confirmed remote deletion. */
  deleted: true;
}

/**
 * Prepare one synchronous remote-delete HTTP request. Requires sdkVersion 2 and object.delete.
 * @param ctx Immutable delete snapshot.
 * @returns Delete request plan validated and executed by the host.
 * @throws A fixed, safe user-facing Error when configuration or record metadata cannot produce a delete request.
 */
export type UPicPrepareDelete = (ctx: UPicDeleteContext) => UPicPreparedDelete;

/**
 * Interpret a remote-delete HTTP response synchronously. Requires sdkVersion 2 and object.delete.
 * @param ctx Original delete context and completed HTTP response.
 * @returns Confirmed deletion marker `{ deleted: true }`.
 * @throws A fixed error if the service did not confirm deletion; never expose its raw body.
 */
export type UPicFinishDelete = (ctx: UPicFinishDeleteContext) => UPicDeleteResult;

/** Native synchronous crypto bridge. Primitive encoding semantics are part of ABI 1. */
export interface UPicHost {
  /** The host implements these primitives; JavaScript implements provider-specific signing. */
  crypto: {
    /**
     * Hash UTF-8 text. Use ctx.file.sha256/md5 for actual file bytes.
     * @param algorithm sha512, sha384, sha256, sha1 or md5. SHA-384/512 require a host implementing the SDK 0.3.0 additions.
     * @param text UTF-8 message.
     * @param options Omit for hex, or supply one encoding string; explicit undefined is not a bridge value.
     * @returns Encoded digest.
     * @throws Error for unsupported inputs or unavailable host crypto.
     */
    digest(algorithm: UPicDigestAlgorithm, text: string, ...options: [] | [encoding: UPicDigestEncoding]): string;
    /**
     * Compute HMAC over UTF-8 message with explicit key-byte decoding.
     * @param algorithm sha512, sha384, sha256, sha1 or md5. SHA-384/512 require a host implementing the SDK 0.3.0 additions.
     * @param key UTF-8 key text or encoded key bytes.
     * @param message UTF-8 message.
     * @param options Omit for hex/utf8 defaults, supply the result encoding, or supply result encoding and key encoding. No undefined placeholders; hex keys mean decoded bytes.
     * @returns Encoded HMAC.
     * @throws Error for unsupported encodings/algorithms or malformed key bytes.
     */
    hmac(algorithm: UPicDigestAlgorithm, key: string, message: string,
      ...options: [] | [encoding: UPicDigestEncoding] | [encoding: UPicDigestEncoding, keyEncoding: UPicKeyEncoding]): string;
    /**
     * Hash explicitly encoded metadata bytes. Requires crypto.bytes on protocol 2.
     * @param options Exact algorithm, bounded data and output encoding. Defaults match the SDK wrapper.
     * @returns Encoded digest of the decoded bytes, never of their textual encoding.
     * @throws Error for malformed options/encodings, unavailable algorithms or data over 32768 bytes.
     */
    digestBytes(options: UPicDigestBytesOptions): string;
    /**
     * Authenticate explicitly encoded metadata bytes. Requires crypto.bytes on protocol 2.
     * @param options Exact algorithm, independently bounded key/message and output encoding.
     * @returns Encoded HMAC; no verification, file access or persistent key handles are implied.
     * @throws Error for malformed options/encodings, unavailable algorithms or key/message over 32768 bytes.
     */
    hmacBytes(options: UPicHMACBytesOptions): string;
    /**
     * Encode UTF-8 text as padded Base64, not arbitrary binary-file content.
     * @param text UTF-8 input.
     * @returns Standard padded Base64.
     * @throws Error if the host cannot encode the input.
     */
    base64(text: string): string;
    /**
     * Obtain OS-generated secure random bytes. Requires crypto.randombytes on protocol 2.
     * @param options Bounded byte count and output encoding; defaults match the SDK wrapper.
     * @returns Encoded random bytes, never a persistent key reference.
     * @throws Error for invalid options, length outside 1..1024 or entropy-source failure.
     */
    randomBytes(options: UPicRandomBytesOptions): string;
    /**
     * RFC 5869 HKDF-SHA256 extract-and-expand. Requires crypto.hkdf.sha256 on protocol 2.
     * @param options Explicit input encodings, each at most 32768 decoded bytes, and bounded output length.
     * @returns Encoded derived bytes; this does not strengthen passwords.
     * @throws Error for malformed/oversized input or output length outside 1..8160.
     */
    hkdfSHA256(options: UPicHKDFSHA256Options): string;
    /**
     * Password derivation using fixed PBKDF2-HMAC-SHA256; requires crypto.pbkdf2.sha256 on protocol 2.
     * @param options Explicit password/salt bytes (<=32768 each), required iterations and optional length/encoding.
     * @returns Derived key bytes; no persistence or implicit password normalization.
     * @throws Error for malformed inputs/options, iterations outside 1..1000000, length outside 1..64, iterations*ceil(length/32)>1000000, or native failure; no input fragments.
     */
    pbkdf2SHA256(options: UPicPBKDF2SHA256Options): string;
    /**
     * Fixed RSASSA-PKCS1-v1_5/SHA-256 signing; requires crypto.rsa.pkcs1v15.sha256 on protocol 2.
     * @param options One bounded unencrypted PEM private key, UTF-8 metadata and output encoding.
     * @returns Encoded signature; no keychain persistence or file reads occur.
     * @throws Error for invalid PEM/DER, unsupported key/algorithm, size limits or native failure.
     */
    rsaSign(options: UPicRSASignOptions): string;
    /**
     * Fixed P-256/SHA-256 signing; requires crypto.ecdsa.p256.sha256 on protocol 2.
     * @param options Bounded single private PEM, original message, explicit signature format and outer encoding.
     * @returns Encoded signature bytes. Signatures need not be deterministic.
     * @throws Error for malformed options/keys, unsupported curve/container, size limits or native failure; no key fragments.
     */
    ecdsaP256Sign(options: UPicECDSAP256SignOptions): string;
    /**
     * Fixed P-256/SHA-256 verification; requires crypto.ecdsa.p256.sha256 on protocol 2.
     * @param options Bounded SPKI public PEM, original message and explicitly formatted/encoded signature.
     * @returns True for an authentic signature; false for a well-formed authentication mismatch.
     * @throws Error for malformed PEM/DER/encoding, unsupported keys, invalid scalar ranges or limits.
     */
    ecdsaP256Verify(options: UPicECDSAP256VerifyOptions): boolean;
    /**
     * AES-GCM metadata encryption. Requires crypto.aes.gcm on protocol 2.
     * @param options Bounded plaintext/AAD, AES key and optional unique 12-byte nonce.
     * @returns Encoded nonce, ciphertext and full 16-byte authentication tag.
     * @throws Error for malformed options, invalid sizes, unavailable crypto or entropy failure.
     */
    aesGCMSeal(options: UPicAEADSealOptions): UPicAEADBox;
    /**
     * Authenticate/decrypt AES-GCM metadata. Requires crypto.aes.gcm on protocol 2.
     * @param options Bounded box, key, original AAD and plaintext output encoding.
     * @returns Authenticated plaintext bytes; no partial or lossy decoded text.
     * @throws Error for malformed input, invalid bounds or any authentication failure.
     */
    aesGCMOpen(options: UPicAEADOpenOptions): string;
    /**
     * IETF ChaCha20-Poly1305 encryption. Requires crypto.chacha20poly1305 on protocol 2.
     * @param options Bounded plaintext/AAD, 32-byte key and optional unique 12-byte nonce.
     * @returns Encoded nonce, ciphertext and full 16-byte authentication tag.
     * @throws Error for malformed options, invalid sizes, unavailable crypto or entropy failure.
     */
    chachaPolySeal(options: UPicAEADSealOptions): UPicAEADBox;
    /**
     * Authenticate/decrypt IETF ChaCha20-Poly1305 metadata. Requires crypto.chacha20poly1305.
     * @param options Bounded box, key, original AAD and plaintext output encoding.
     * @returns Authenticated plaintext bytes in the chosen encoding.
     * @throws Error for malformed input, invalid bounds or any authentication failure.
     */
    chachaPolyOpen(options: UPicAEADOpenOptions): string;
  };
}

declare global {
  /** Host-injected capability; the SDK does not replace or extend it. */
  const uPic: UPicHost;
  /** Standalone ABI entry generated from the plugin's ESM export. */
  function prepareUpload(ctx: UPicContext): UPicPreparedUpload | UPicPreparedStep;
  /** Standalone ABI completion entry; never returns a Promise. */
  function finishUpload(ctx: UPicFinishContext): UPicResult;
}
