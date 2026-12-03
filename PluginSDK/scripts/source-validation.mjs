/** Build-time authoring checks. Parses source only; it never executes plugin JavaScript. */
import { parse } from 'acorn';
import { analyze } from 'eslint-scope';
import { AuthoringError } from './diagnostics.mjs';

// Deliberately limited to portable ECMAScript intrinsics plus the one native ABI capability.
// Promise, Function/eval and global-object access are not part of this synchronous authoring contract.
const allowedGlobals = new Set([
  'undefined', 'NaN', 'Infinity', 'Object', 'Array', 'String', 'Number', 'Boolean', 'BigInt',
  'Math', 'Date', 'JSON', 'RegExp', 'Map', 'Set', 'WeakMap', 'WeakSet', 'Symbol',
  'Error', 'TypeError', 'RangeError', 'SyntaxError', 'ReferenceError', 'URIError', 'EvalError',
  'ArrayBuffer', 'DataView', 'Int8Array', 'Uint8Array', 'Uint8ClampedArray', 'Int16Array',
  'Uint16Array', 'Int32Array', 'Uint32Array', 'Float32Array', 'Float64Array', 'BigInt64Array',
  'BigUint64Array', 'parseInt', 'parseFloat', 'isNaN', 'isFinite',
  'encodeURI', 'encodeURIComponent', 'decodeURI', 'decodeURIComponent', 'uPic',
]);

/**
 * Traverse parser-produced nodes, including expressions esbuild cannot resolve statically.
 * @param {import('acorn').Node} node Parsed JavaScript AST node.
 * @param {(node: import('acorn').Node) => void} visit Callback for every AST node.
 * @returns {void}
 */
function walk(node, visit) {
  visit(node);
  for (const value of Object.values(node)) {
    if (Array.isArray(value)) {
      for (const child of value) if (child && typeof child.type === 'string') walk(child, visit);
    } else if (value && typeof value.type === 'string') walk(value, visit);
  }
}

/**
 * Validate author-time syntax/capability references and, for the entry module, hook declarations.
 * This catches common unsupported constructs, not every possible runtime behavior or obfuscation.
 * The native VM remains responsible for capabilities, return values, limits and task authorization.
 * @param {string} source UTF-8 .mjs source to parse; never evaluated.
 * @param {{path: string, entry?: boolean, requireDeleteHooks?: boolean}} options Diagnostic path, entry-module flag, and optional object.delete hook requirement.
 * @returns {void}
 * @throws {Error} For runtime import, unavailable unbound globals or invalid ABI hook declarations.
 */
export function validateSource(source, { path, entry = false, requireDeleteHooks = false }) {
  let program;
  try { program = parse(source, { ecmaVersion: 2022, sourceType: 'module', locations: true, ranges: true }); }
  catch (error) {
    throw new AuthoringError('Invalid JavaScript syntax; check this location.', {
      file: path, line: error.loc?.line, column: Number.isInteger(error.loc?.column) ? error.loc.column + 1 : undefined,
    });
  }
  const fail = (node, message) => {
    throw new AuthoringError(message, { file: path, line: node.loc.start.line, column: node.loc.start.column + 1 });
  };
  walk(program, node => {
    if (node.type === 'ImportExpression') fail(node, 'Runtime module loading is not supported; use static ESM imports.');
  });
  const scopes = analyze(program, { ecmaVersion: 2022, sourceType: 'module', optimistic: false, ignoreEval: false });
  for (const reference of scopes.globalScope.through) {
    const name = reference.identifier.name;
    if (name === 'require') fail(reference.identifier, 'Runtime module loading is not supported; use static ESM imports.');
    if (!allowedGlobals.has(name)) fail(reference.identifier, 'Unsupported global; ABI 1 exposes ECMAScript intrinsics and uPic only.');
  }
  if (!entry) return;

  const declarations = new Map();
  const exports = new Map();
  for (const statement of program.body) {
    const declaration = statement.type === 'ExportNamedDeclaration' ? statement.declaration : statement;
    if (declaration?.type === 'FunctionDeclaration') declarations.set(declaration.id.name, declaration);
    if (declaration?.type === 'VariableDeclaration' && declaration.kind === 'const') {
      for (const item of declaration.declarations) {
        if (item.id.type === 'Identifier') declarations.set(item.id.name, item.init);
      }
    }
    if (statement.type !== 'ExportNamedDeclaration') continue;
    if (declaration?.type === 'FunctionDeclaration') exports.set(declaration.id.name, declaration.id.name);
    if (declaration?.type === 'VariableDeclaration') {
      for (const item of declaration.declarations) if (item.id.type === 'Identifier') exports.set(item.id.name, item.id.name);
    }
    for (const specifier of statement.specifiers) {
      const name = specifier.exported.name ?? specifier.exported.value;
      exports.set(name, statement.source ? null : specifier.local.name);
    }
  }
  const moduleScope = scopes.scopes.find(scope => scope.type === 'module');
  const requiredHooks = requireDeleteHooks
    ? ['prepareUpload', 'finishUpload', 'prepareDelete', 'finishDelete']
    : ['prepareUpload', 'finishUpload'];
  if (!requireDeleteHooks && (exports.has('prepareDelete') || exports.has('finishDelete'))) {
    fail(program, 'prepareDelete and finishDelete require sdkVersion 2 and requiredCapabilities including object.delete.');
  }
  for (const hook of requiredHooks) {
    const local = exports.get(hook);
    const declaration = local && declarations.get(local);
    if (!declaration || !['FunctionDeclaration', 'FunctionExpression', 'ArrowFunctionExpression'].includes(declaration.type)) {
      fail(program, `${hook} must export a locally declared function or const function; wrap imported helpers in a local hook.`);
    }
    if (declaration.async || declaration.generator) fail(declaration, `${hook} must be a synchronous non-generator function.`);
    const binding = moduleScope?.set.get(local);
    if (binding?.references.some(reference => reference.isWrite() && !reference.init)) {
      fail(declaration, `${hook} binding must not be reassigned after declaration.`);
    }
  }
}
