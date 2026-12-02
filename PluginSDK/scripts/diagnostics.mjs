/** Author-tool diagnostics: retain public locations, never parser excerpts or source lines. */

/** A deliberately authored diagnostic safe for CLI output; never wrap arbitrary error messages. */
export class AuthoringError extends Error {
  /**
   * @param {string} message Static explanation, optionally containing public field indexes.
   * @param {{file?: string, line?: number, column?: number}} [location] Public source location, with one-based coordinates.
   */
  constructor(message, { file, line, column } = {}) {
    const path = file ? file.replace(/[\x00-\x1f\x7f]/g, '?').slice(0, 240) : '';
    const position = path && Number.isInteger(line) && line > 0
      ? `:${line}${Number.isInteger(column) && column > 0 ? `:${column}` : ''}` : '';
    super(`${path ? `${path}${position}: ` : ''}${message}`);
    this.name = 'AuthoringError';
  }
}

/**
 * Parse a manifest without retaining a JSON parser's input excerpts in an error.
 * @param {string} source Manifest JSON text, never included in diagnostics.
 * @returns {import('../types.js').UPicPluginManifest} Parsed value; structural validation remains separate.
 * @throws {AuthoringError} For malformed JSON, with numeric location when Node supplies one.
 */
export function parseManifestJSON(source) {
  try { return JSON.parse(source); }
  catch (error) {
    // Extract only the trailing numeric coordinates, never the parser's message.
    const position = error instanceof SyntaxError ? /\(line (\d+) column (\d+)\)$/.exec(error.message) : null;
    throw new AuthoringError('Invalid JSON; check manifest syntax.', {
      file: 'manifest.json', line: position ? Number(position[1]) : undefined,
      column: position ? Number(position[2]) : undefined,
    });
  }
}

/**
 * Format only explicitly safe diagnostics and known filesystem failures.
 * @param {unknown} error Tool failure; arbitrary messages, stacks and source snippets are not printed.
 * @returns {string} Actionable bounded CLI message.
 */
export function diagnosticMessage(error) {
  if (error instanceof AuthoringError) return error.message;
  const code = error && typeof error === 'object' && 'code' in error ? error.code : undefined;
  if (code === 'ENOENT') return 'Required file or directory is missing; check --plugin, manifest.json, plugin.mjs and generated plugin.js.';
  if (code === 'EACCES' || code === 'EPERM') return 'Cannot access a required file or directory; check source and output permissions.';
  if (code === 'ENOSPC') return 'Not enough disk space to write the plugin artifact.';
  if (code === 'EISDIR' || code === 'ENOTDIR') return 'A source or output path has the wrong file type; check the selected paths.';
  return 'Plugin tool failed; check the source files and output directory. Internal error details were withheld.';
}

/**
 * Preserve our own source diagnostics through esbuild without forwarding esbuild's source excerpts.
 * @param {unknown} error Bundler failure.
 * @returns {AuthoringError} Safe errors with actual source locations when available.
 */
export function bundlerDiagnostic(error) {
  const errors = error && typeof error === 'object' && 'errors' in error && Array.isArray(error.errors) ? error.errors : [];
  const messages = errors.slice(0, 10).map(issue => {
    if (issue.detail instanceof AuthoringError) return issue.detail.message;
    const location = issue.location;
    return new AuthoringError('Module could not be bundled; check static imports, exported names and ES2020 syntax.', {
      file: typeof location?.file === 'string' ? location.file : undefined,
      line: location?.line, column: Number.isInteger(location?.column) ? location.column + 1 : undefined,
    }).message;
  });
  return new AuthoringError(messages.length ? messages.join('\n') : diagnosticMessage(error));
}

/**
 * Run a CLI without letting Node print uncaught errors and their input excerpts.
 * @param {'Build' | 'Package'} name Public command name.
 * @param {() => Promise<void>} action Command body; success output is unchanged.
 * @returns {Promise<void>}
 */
export async function runCLI(name, action) {
  try { await action(); }
  catch (error) { console.error(`${name}: ${diagnosticMessage(error)}`); process.exitCode = 1; }
}
