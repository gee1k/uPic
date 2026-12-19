/** @module imgur Imgur image upload supporting Client ID, Access Token, OAuth2 Refresh Token renewal, and album targeting. */
import { field, jsonObject, jsonResponse, resultURL, trimmedSecret, text, validateFile } from '@upic/plugin-sdk';

const API_BASE = 'https://api.imgur.com';
const FORM_CONTENT_TYPE = 'application/x-www-form-urlencoded';

/**
 * Encode flat string parameters as application/x-www-form-urlencoded.
 * @param {Record<string, string>} params Key/value pairs.
 * @returns {string} Encoded form payload.
 */
function encodeForm(params) {
  return Object.entries(params)
    .map(([key, value]) => `${encodeURIComponent(key)}=${encodeURIComponent(value)}`)
    .join('&');
}

/**
 * Build the final Imgur image multipart upload request.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Upload context.
 * @param {string} authorization Validated Authorization header value.
 * @param {string} [album] Optional album ID or anonymous album deletehash.
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload} Final multipart image upload request.
 */
function buildImageUpload(ctx, authorization, album) {
  /** @type {Record<string, string>} */
  const fields = { type: 'file', name: ctx.file.name };
  if (album) fields.album = album;
  return {
    url: `${API_BASE}/3/image`,
    method: 'POST',
    headers: { Authorization: authorization },
    body: { kind: 'multipart', fileField: 'image', fields },
    idempotent: false,
  };
}

/**
 * Parse and validate an opaque step state JSON object returned by our earlier prepareUpload turn.
 * @param {string | undefined} raw Step state string from ctx.step.state.
 * @returns {{stage: string, accessToken?: string}} Validated step state.
 */
function parseState(raw) {
  if (typeof raw !== 'string' || !raw) throw new Error('Imgur upload preparation state is missing');
  let parsed;
  try { parsed = JSON.parse(raw); } catch { throw new Error('Imgur upload preparation state is invalid'); }
  const obj = jsonObject(parsed, 'Imgur');
  const stage = text(obj.stage, 'preparation stage');
  if (obj.accessToken !== undefined) {
    return { stage, accessToken: text(obj.accessToken, 'access token') };
  }
  return { stage };
}

/**
 * Build a step request to list the authenticated account's albums.
 * @param {string} accessToken Bearer access token.
 * @returns {import('@upic/plugin-sdk').UPicPreparedStep} Preparation step request.
 */
function requestListAlbums(accessToken) {
  return {
    nextRequest: {
      method: 'GET',
      url: `${API_BASE}/3/account/me/albums`,
      headers: { Authorization: `Bearer ${accessToken}` },
    },
    state: JSON.stringify({ stage: 'listAlbums', accessToken }),
  };
}

/**
 * Build a step request to create a new album on the authenticated account.
 * @param {string} accessToken Bearer access token.
 * @param {string} title Album title.
 * @param {string} privacy Album privacy (`hidden`, `public`, or `secret`).
 * @returns {import('@upic/plugin-sdk').UPicPreparedStep} Preparation step request.
 */
function requestCreateAlbum(accessToken, title, privacy) {
  return {
    nextRequest: {
      method: 'POST',
      url: `${API_BASE}/3/album`,
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'Content-Type': FORM_CONTENT_TYPE,
      },
      body: encodeForm({ title, privacy }),
    },
    state: JSON.stringify({ stage: 'createAlbum', accessToken }),
  };
}

/**
 * Prepare an Imgur image upload, optionally refreshing OAuth2 access tokens and finding or creating a target album.
 * @param {import('@upic/plugin-sdk').UPicContext} ctx Immutable upload task snapshot (with optional `step` response).
 * @returns {import('@upic/plugin-sdk').UPicPreparedUpload | import('@upic/plugin-sdk').UPicPreparedStep} Intermediate step request or final multipart image upload.
 * @throws {Error} For non-image files, unknown modes, missing credentials, or failed token/album requests.
 */
export function prepareUpload(ctx) {
  validateFile(ctx);
  if (!ctx.file.mimeType.startsWith('image/')) throw new Error('This Imgur plugin accepts images only');

  const mode = field(ctx, 'authMode', 'clientID');
  if (mode !== 'clientID' && mode !== 'accessToken' && mode !== 'refreshToken') {
    throw new Error('Unknown Imgur authentication mode');
  }

  const albumMode = field(ctx, 'albumMode', 'none');
  if (albumMode !== 'none' && albumMode !== 'id' && albumMode !== 'title') {
    throw new Error('Unknown Imgur album mode');
  }
  const albumPrivacy = field(ctx, 'albumPrivacy', 'hidden');
  if (albumPrivacy !== 'hidden' && albumPrivacy !== 'public' && albumPrivacy !== 'secret') {
    throw new Error('Unknown Imgur album privacy');
  }
  if (albumMode === 'title' && mode === 'clientID') {
    throw new Error('Imgur album lookup by name requires Access Token or Refresh Token authentication');
  }
  const albumValue = albumMode === 'none' ? '' : field(ctx, 'album').trim();
  if (albumMode !== 'none' && !albumValue) {
    throw new Error('album is required');
  }

  // Subsequent host-mediated preparation step turns.
  if (ctx.step) {
    const state = parseState(ctx.step.state);

    if (state.stage === 'refreshToken') {
      const tokenBody = jsonResponse(ctx.step.response, { label: 'Imgur OAuth' });
      const accessToken = text(tokenBody.access_token, 'Imgur access token');
      if (albumMode === 'title') {
        return requestListAlbums(accessToken);
      }
      return buildImageUpload(ctx, `Bearer ${accessToken}`, albumMode === 'id' ? albumValue : undefined);
    }

    if (state.stage === 'listAlbums') {
      const accessToken = text(state.accessToken, 'Imgur access token');
      const albumsBody = jsonResponse(ctx.step.response, { label: 'Imgur' });
      if (albumsBody.success !== true || !Array.isArray(albumsBody.data)) {
        throw new Error('Imgur did not return the account album list');
      }
      for (const item of albumsBody.data) {
        if (item && typeof item === 'object' && !Array.isArray(item)) {
          const entry = /** @type {Record<string, unknown>} */ (item);
          if (entry.title === albumValue && typeof entry.id === 'string' && entry.id) {
            return buildImageUpload(ctx, `Bearer ${accessToken}`, entry.id);
          }
        }
      }
      return requestCreateAlbum(accessToken, albumValue, albumPrivacy);
    }

    if (state.stage === 'createAlbum') {
      const accessToken = text(state.accessToken, 'Imgur access token');
      const createdBody = jsonResponse(ctx.step.response, { label: 'Imgur' });
      if (createdBody.success !== true || !createdBody.data) {
        throw new Error('Imgur did not confirm album creation');
      }
      const created = jsonObject(createdBody.data, 'Imgur');
      const albumID = text(created.id, 'Imgur album ID');
      return buildImageUpload(ctx, `Bearer ${accessToken}`, albumID);
    }

    throw new Error('Unknown Imgur preparation stage');
  }

  // Initial turn (step 0): validate required credentials synchronously up front.
  if (mode === 'clientID') {
    const clientID = trimmedSecret(ctx, 'clientID');
    return buildImageUpload(ctx, `Client-ID ${clientID}`, albumMode === 'id' ? albumValue : undefined);
  }

  if (mode === 'accessToken') {
    const accessToken = trimmedSecret(ctx, 'accessToken');
    if (albumMode === 'title') {
      return requestListAlbums(accessToken);
    }
    return buildImageUpload(ctx, `Bearer ${accessToken}`, albumMode === 'id' ? albumValue : undefined);
  }

  // Refresh Token mode: exchange refresh_token for a fresh access_token before uploading.
  const clientID = trimmedSecret(ctx, 'clientID');
  const clientSecret = trimmedSecret(ctx, 'clientSecret');
  const refreshToken = trimmedSecret(ctx, 'refreshToken');
  return {
    nextRequest: {
      method: 'POST',
      url: `${API_BASE}/oauth2/token`,
      headers: { 'Content-Type': FORM_CONTENT_TYPE },
      body: encodeForm({
        client_id: clientID,
        client_secret: clientSecret,
        refresh_token: refreshToken,
        grant_type: 'refresh_token',
      }),
    },
    state: JSON.stringify({ stage: 'refreshToken' }),
  };
}

/**
 * Require Imgur's explicit success confirmation and image ID; never persist anonymous deletehash.
 * @param {import('@upic/plugin-sdk').UPicFinishContext} ctx Original task and host response.
 * @returns {import('@upic/plugin-sdk').UPicResult} Direct image link and non-secret image ID.
 * @throws {Error} For HTTP/JSON/provider errors or unsafe result URLs, without reflecting response bodies.
 */
export function finishUpload(ctx) {
  const data = jsonResponse(ctx.response, { label: 'Imgur' });
  if (data.success !== true || !data.data) throw new Error('Imgur did not confirm the upload');
  const image = jsonObject(data.data, 'Imgur');
  if (typeof image.id !== 'string' || !image.id) throw new Error('Imgur did not confirm the upload');
  return { url: resultURL(image.link), remoteID: image.id };
}
