/** Build/package checks for native features. These declarations grant no permissions. */
export const supportedRuntimeCapabilities = Object.freeze(['crypto.sha384', 'crypto.sha512', 'crypto.randombytes', 'crypto.hkdf.sha256', 'crypto.rsa.pkcs1v15.sha256', 'crypto.aes.gcm', 'crypto.chacha20poly1305', 'crypto.bytes', 'config.multiline', 'config.presets', 'crypto.ecdsa.p256.sha256', 'crypto.pbkdf2.sha256', 'upload.naming', 'metadata.localization', 'object.delete', 'upload.steps']);

/** Check native dependencies without evaluating plugin code. */
export function validateRuntimeRequirements(manifest) {
  const required = manifest.requiredCapabilities ?? [];
  if (!Array.isArray(required) || required.length > 32 || new Set(required).size !== required.length
      || !Array.from(required).every(value => typeof value === 'string' && value.length <= 64
        && /^[a-z][a-z0-9]*(?:\.[a-z][a-z0-9]*)+$/.test(value))) {
    throw new Error('Invalid requiredCapabilities declaration');
  }
  if (manifest.minHostVersion !== undefined) validateVersion(manifest.minHostVersion, 'minHostVersion');
  const naming = manifest.fileSaveCapability;
  if (naming != null && !['serverAssigned', 'filename', 'objectKey'].includes(naming)) throw new Error('Invalid fileSaveCapability');
  if (naming != null && naming !== 'serverAssigned' && !required.includes('upload.naming')) {
    throw new Error('fileSaveCapability requires upload.naming in requiredCapabilities');
  }
  if (manifest.localizations != null && typeof manifest.localizations === 'object' && Object.keys(manifest.localizations).length
      && !required.includes('metadata.localization')) {
    throw new Error('localizations require metadata.localization in requiredCapabilities');
  }
  if (required.some(value => !supportedRuntimeCapabilities.includes(value))) throw new Error('Unknown required runtime capability');
}

export function validateVersion(value, label = 'Version') {
  if (typeof value !== 'string' || !/^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$/.test(value)) {
    throw new Error(label + ' must be major.minor.patch');
  }
}

/** Compare validated major.minor.patch versions in numeric order. */
export function compareVersion(a, b) {
  const left = a.split('.').map(Number), right = b.split('.').map(Number);
  return left[0] - right[0] || left[1] - right[1] || left[2] - right[2];
}
