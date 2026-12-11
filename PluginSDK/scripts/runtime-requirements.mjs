/** Build/package checks for native features. These declarations grant no permissions. */
export const supportedRuntimeCapabilities = Object.freeze(['crypto.sha384', 'crypto.sha512', 'crypto.randombytes', 'crypto.hkdf.sha256', 'crypto.rsa.pkcs1v15.sha256', 'crypto.aes.gcm', 'crypto.chacha20poly1305', 'crypto.bytes', 'config.multiline', 'config.presets', 'crypto.ecdsa.p256.sha256', 'crypto.pbkdf2.sha256', 'upload.naming', 'metadata.localization', 'object.delete', 'upload.steps']);

/**
 * Check the explicit runtime contract without evaluating the plugin or probing a host.
 * Protocol 2 has protocol 1's hook/JSON shape but makes requirements mandatory to enforce.
 * Older hosts reject protocol 2 through their existing sdkVersion check.
 * @param {Pick<import('../types.js').UPicPluginManifest, 'sdkVersion' | 'requiredCapabilities' | 'fileSaveCapability' | 'localizations'>} manifest Parsed protocol metadata.
 * @returns {void}
 * @throws {Error} For an unsupported protocol, malformed/unknown requirements, or requirements on protocol 1.
 */
export function validateRuntimeRequirements(manifest) {
  if (![1, 2].includes(manifest.sdkVersion)) throw new Error('Unsupported plugin protocol (sdkVersion must be 1 or 2)');
  const required = manifest.requiredCapabilities ?? [];
  if (!Array.isArray(required) || required.length > 32 || new Set(required).size !== required.length
      || !Array.from(required).every(value => typeof value === 'string' && value.length <= 64
        && /^[a-z][a-z0-9]*(?:\.[a-z][a-z0-9]*)+$/.test(value))) {
    throw new Error('Invalid requiredCapabilities declaration');
  }
  if (manifest.sdkVersion === 1 && required.length) throw new Error('requiredCapabilities requires plugin protocol sdkVersion 2');
  const naming = manifest.fileSaveCapability;
  if (naming != null && !['serverAssigned', 'filename', 'objectKey'].includes(naming)) throw new Error('Invalid fileSaveCapability');
  if (naming != null && naming !== 'serverAssigned' && (manifest.sdkVersion !== 2 || !required.includes('upload.naming'))) {
    throw new Error('fileSaveCapability requires sdkVersion 2 and requiredCapabilities including upload.naming');
  }
  if (manifest.localizations != null && typeof manifest.localizations === 'object' && Object.keys(manifest.localizations).length
      && (manifest.sdkVersion !== 2 || !required.includes('metadata.localization'))) {
    throw new Error('localizations requires sdkVersion 2 and requiredCapabilities including metadata.localization');
  }
  if (required.some(value => !supportedRuntimeCapabilities.includes(value))) throw new Error('Unknown required runtime capability');
}
