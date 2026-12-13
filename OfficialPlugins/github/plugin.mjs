/** @module github GitHub Contents API upload (PUT) and remote delete (DELETE) implementation. */
import { deleteJSONResponse, encode, encodePath, endpoint, field, jsonObject, jsonResponse, resultURL, safePath, secret, text, validateFile } from '@upic/plugin-sdk';

const API_VERSION = '2022-11-28';

/**
 * Validate repository coordinates and return normalized owner, repo, and branch values.
 * @param {Pick<import('@upic/plugin-sdk').UPicContext, 'config'>} ctx Upload or delete context.
 * @returns {{owner: string, repo: string, branch: string}} Validated GitHub repository coordinates.
 */
function repoTarget(ctx) {
  const owner = field(ctx, 'owner').trim();
  if (!/^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$/.test(owner)) throw new Error('Invalid GitHub repository owner');
  const repo = field(ctx, 'repo').trim();
  if (!/^[A-Za-z0-9._-]{1,100}$/.test(repo) || repo === '.' || repo === '..') throw new Error('Invalid GitHub repository name');
  const branch = field(ctx, 'branch', 'main').trim();
  if (!branch || branch.startsWith('/') || branch.endsWith('/') || branch.includes('..') || /[\s?#\\]/.test(branch)) {
    throw new Error('Invalid GitHub branch name');
  }
  return { owner, repo, branch };
}

/**
 * Validate a decoded repository-relative path without leading or empty segments.
 * @param {string} rawKey Decoded object key.
 * @returns {string} Repository-relative path suitable for GitHub Contents API.
 */
function repoPath(rawKey) {
  const clean = safePath(rawKey).replace(/^\/+/, '');
  if (!clean || clean.endsWith('/') || clean.split('/').some(segment => !segment)) {
    throw new Error('GitHub file path must not contain empty segments');
  }
  return clean;
}

/**
 * Build standard authenticated GitHub REST API headers.
 * @param {Pick<import('@upic/plugin-sdk').UPicContext, 'secrets'>} ctx Upload or delete context.
 * @returns {Record<string, string>} Authenticated GitHub JSON request headers.
 */
function githubHeaders(ctx) {
  const token = text(secret(ctx, 'token').replace(/^(?:Bearer|token)\s+/i, '').trim(), 'token');
  return {
    Accept: 'application/vnd.github+json',
    Authorization: `Bearer ${token}`,
    'Content-Type': 'application/json',
    'User-Agent': 'uPic',
    'X-GitHub-Api-Version': API_VERSION,
  };
}

/**
 * Compute the public HTTP/HTTPS URL using an optional custom CDN base (preserving literal @ for jsDelivr)
 * or falling back to raw.githubusercontent.com.
 * @param {Pick<import('@upic/plugin-sdk').UPicContext, 'config'>} ctx Task context.
 * @param {{owner: string, repo: string, branch: string}} targetRepo Repository coordinates.
 * @param {string} path Validated repository-relative file path.
 * @returns {string} Validated public HTTP/HTTPS URL.
 */
function publicURL(ctx, targetRepo, path) {
  const custom = ctx.config.customBaseURL?.trim();
  if (custom) {
    const base = endpoint(custom, { allowHTTP: true });
    const encodedBase = base.path ? encodePath(base.path).replace(/%40/g, '@') : '';
    return resultURL(`${base.origin}${encodedBase}/${encodePath(path)}`);
  }
  return resultURL(
    `https://raw.githubusercontent.com/${encode(targetRepo.owner)}/${encode(targetRepo.repo)}/${encodePath(targetRepo.branch)}/${encodePath(path)}`,
  );
}

/**
 * Prepare a GitHub Contents API file creation request (`PUT /repos/{owner}/{repo}/contents/{path}`).
 * The native host Base64-encodes the staged file bytes into the `content` JSON field.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} JSON-Base64 PUT upload plan.
 * @throws {Error} For invalid repository settings, path, token, or custom CDN base URL.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  const targetRepo = repoTarget(ctx);
  const path = repoPath(ctx.objectKey);
  const rawMessage = ctx.config.commitMessage?.trim();
  const message = rawMessage ? text(rawMessage, 'commitMessage') : 'Upload via uPic';
  return {
    url: `https://api.github.com/repos/${encode(targetRepo.owner)}/${encode(targetRepo.repo)}/contents/${encodePath(path)}`,
    method: 'PUT',
    headers: githubHeaders(ctx),
    body: { kind: 'json-base64', fileField: 'content', fields: { message, branch: targetRepo.branch } },
    idempotent: false,
    resultURL: publicURL(ctx, targetRepo, path),
  };
}

/**
 * Validate GitHub Contents API PUT success and persist the Git blob SHA as remoteID for future deletion.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original task, prepared request, and response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Public URL and Git blob SHA.
 * @throws {Error} For HTTP/JSON errors, missing content SHA, or invalid result URL.
 */
export function finishUpload(ctx) {
  const payload = jsonResponse(ctx.response, { statuses: [200, 201], label: 'GitHub' });
  const content = jsonObject(payload.content, 'GitHub');
  if (typeof content.sha !== 'string' || !/^[a-f0-9]{40,64}$/.test(content.sha)) {
    throw new Error('GitHub did not confirm the uploaded blob SHA');
  }
  return { url: resultURL(ctx.prepared.resultURL), remoteID: content.sha };
}

/**
 * Prepare a GitHub Contents API file deletion request (`DELETE /repos/{owner}/{repo}/contents/{path}`).
 * Requires both the repository path (`record.remoteKey`) and the Git blob SHA (`record.remoteID`).
 * @param {import('@upic/plugin-sdk').UPicDeleteContext} ctx Immutable delete task snapshot.
 * @returns {import('@upic/plugin-sdk').UPicPreparedDelete} Authenticated DELETE request with JSON body.
 * @throws {Error} For invalid repository coordinates, missing path/SHA, or missing token.
 */
export function prepareDelete(ctx) {
  const targetRepo = repoTarget(ctx);
  const path = repoPath(ctx.record?.remoteKey || '');
  const sha = text(ctx.record?.remoteID, 'GitHub file sha');
  if (!/^[a-f0-9]{40,64}$/.test(sha)) throw new Error('Invalid GitHub file SHA');
  return {
    method: 'DELETE',
    url: `https://api.github.com/repos/${encode(targetRepo.owner)}/${encode(targetRepo.repo)}/contents/${encodePath(path)}`,
    headers: githubHeaders(ctx),
    body: JSON.stringify({ message: 'Delete via uPic', sha, branch: targetRepo.branch }),
  };
}

/**
 * Confirm GitHub Contents API deletion commit without exposing raw response bodies.
 * @param {import('@upic/plugin-sdk').UPicFinishDeleteContext} ctx Delete task and HTTP response.
 * @returns {import('@upic/plugin-sdk').UPicDeleteResult} Confirmed deletion marker.
 * @throws {Error} For HTTP/JSON errors or missing commit confirmation.
 */
export function finishDelete(ctx) {
  const payload = deleteJSONResponse(ctx.response, { statuses: [200], label: 'GitHub' });
  jsonObject(payload.commit, 'GitHub');
  return { deleted: true };
}
