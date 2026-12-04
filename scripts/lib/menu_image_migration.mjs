/**
 * Pure, deterministic planning and transformation logic for migrating
 * menu item images (external URLs and inline Data URIs) to Cloudinary.
 *
 * Contains zero network or filesystem I/O.
 */

const MIME_TO_EXT = Object.freeze({
  'image/jpeg': 'jpg',
  'image/jpg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'image/gif': 'gif',
  'image/avif': 'avif',
});

/**
 * Normalizes a label + document ID into a deterministic, URL-safe filename.
 * @param {string} name
 * @param {string} id
 * @param {string} ext
 * @returns {string}
 */
export function slugifyFilename(name, id, ext = 'jpg') {
  const cleanName = String(name || '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
  const cleanId = String(id || '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
  const cleanExt = String(ext || 'jpg')
    .toLowerCase()
    .replace(/[^a-z0-9]/g, '') || 'jpg';

  const parts = [cleanName, cleanId].filter(Boolean);
  const stem = parts.length > 0 ? parts.join('-') : 'menu-item';
  return `${stem}.${cleanExt}`;
}

/**
 * Returns true iff [url] is an HTTPS Cloudinary URL for the given [cloudName].
 * @param {string | null | undefined} url
 * @param {string} cloudName
 * @returns {boolean}
 */
export function isCloudinaryUrl(url, cloudName) {
  if (typeof url !== 'string' || !url.trim()) return false;
  const trimmed = url.trim();
  const normalizedCloud = String(cloudName || '').trim();
  if (!normalizedCloud) return false;
  const prefix = `https://res.cloudinary.com/${normalizedCloud}/`;
  return trimmed.startsWith(prefix);
}

/**
 * Extracts all MenuItem entries (`id`, `name`, `imageUrl`) from Dart source
 * in deterministic declaration order.
 * @param {string} dartSource
 * @returns {Array<{ id: string, name: string, imageUrl: string }>}
 */
export function parseSeedMenuEntries(dartSource) {
  if (typeof dartSource !== 'string') {
    throw new TypeError('dartSource must be a string');
  }

  const blockRegex = /const\s+MenuItem\s*\(([\s\S]*?)\)\s*,/g;
  const entries = [];

  for (const match of dartSource.matchAll(blockRegex)) {
    const body = match[1];
    const idMatch = body.match(/\bid:\s*'([^']+)'/);
    const nameMatch = body.match(/\bname:\s*'([^']+)'/);
    const urlMatch = body.match(/\bimageUrl:\s*'([^']+)'/);

    if (idMatch && urlMatch) {
      entries.push({
        id: idMatch[1],
        name: nameMatch ? nameMatch[1] : idMatch[1],
        imageUrl: urlMatch[1],
      });
    }
  }

  return entries;
}

/**
 * Deduplicates non-Cloudinary external URLs while preserving first-seen order.
 * Each unique URL receives a deterministic filename from its first MenuItem ID.
 *
 * @param {Array<{ id: string, name: string, imageUrl: string }>} entries
 * @param {string} cloudName
 * @returns {Array<{ sourceUrl: string, canonicalId: string, filename: string, itemIds: string[] }>}
 */
export function buildUniqueUrlPlan(entries, cloudName) {
  const byUrl = new Map();

  for (const entry of entries) {
    const url = (entry.imageUrl || '').trim();
    if (!url || !url.startsWith('http')) continue;
    if (isCloudinaryUrl(url, cloudName)) continue;

    if (!byUrl.has(url)) {
      byUrl.set(url, {
        sourceUrl: url,
        canonicalId: entry.id,
        filename: `${entry.id}.jpg`,
        itemIds: [entry.id],
      });
    } else {
      byUrl.get(url).itemIds.push(entry.id);
    }
  }

  return Array.from(byUrl.values());
}

/**
 * Parses and decodes a `data:image/<subtype>;base64,<data>` URI into binary bytes.
 * @param {string} dataUri
 * @param {string} name
 * @param {string} docId
 * @returns {{ mimeType: string, extension: string, bytes: Buffer, filename: string }}
 */
export function parseDataUriImage(dataUri, name, docId) {
  if (typeof dataUri !== 'string') {
    throw new Error('Invalid image data URI: expected string');
  }

  const match = dataUri.trim().match(/^data:(image\/[a-zA-Z0-9.+-]+);base64,([\s\S]*)$/);
  if (!match) {
    throw new Error(`Invalid image data URI for doc ${docId}`);
  }

  const mimeType = match[1].toLowerCase();
  const base64Payload = match[2].replace(/\s+/g, '');
  if (!base64Payload) {
    throw new Error(`Empty base64 payload for doc ${docId}`);
  }

  const bytes = Buffer.from(base64Payload, 'base64');
  if (bytes.length === 0) {
    throw new Error(`Decoded image bytes are empty for doc ${docId}`);
  }

  const extension = MIME_TO_EXT[mimeType] || mimeType.split('/')[1] || 'jpg';
  const filename = slugifyFilename(name, docId, extension);

  return { mimeType, extension, bytes, filename };
}

/**
 * Deterministically replaces every mapped source URL in [sourceText] with its
 * target Cloudinary URL without altering surrounding whitespace or formatting.
 *
 * @param {string} sourceText
 * @param {Record<string, string>} urlMap
 * @param {{ strictNoUnsplash?: boolean }} [options]
 * @returns {{ updatedText: string, replacementCount: number }}
 */
export function rewriteUrlsInText(sourceText, urlMap, options = {}) {
  const { strictNoUnsplash = true } = options;
  let updatedText = sourceText;
  let replacementCount = 0;

  // Deterministic code-point order: sort longest sourceUrl first to avoid prefix collisions
  const sortedEntries = Object.entries(urlMap).sort(([a], [b]) => {
    if (b.length !== a.length) return b.length - a.length;
    return a < b ? -1 : a > b ? 1 : 0;
  });

  for (const [sourceUrl, targetUrl] of sortedEntries) {
    if (!sourceUrl || !targetUrl || sourceUrl === targetUrl) continue;
    const parts = updatedText.split(sourceUrl);
    if (parts.length > 1) {
      replacementCount += parts.length - 1;
      updatedText = parts.join(targetUrl);
    }
  }

  if (strictNoUnsplash && /https?:\/\/images\.unsplash\.com\//i.test(updatedText)) {
    const leftover = updatedText.match(/https?:\/\/images\.unsplash\.com\/[^\s'"]+/)?.[0] || '';
    throw new Error(`Unmapped Unsplash URL remained after rewrite: ${leftover}`);
  }

  return { updatedText, replacementCount };
}

/**
 * Computes a deterministic, minimal list of Firestore document patches
 * (`menu` or `menu_items`) required so all documents point to Cloudinary.
 *
 * @param {string} collection
 * @param {Array<{ id: string, name?: string, imageUrl?: string }>} documents
 * @param {Record<string, string>} urlMap
 * @param {Record<string, string>} docIdUrlMap
 * @param {string} cloudName
 * @returns {Array<{ collection: string, docId: string, nextImageUrl: string, reason: 'external-url' | 'data-uri' }>}
 */
export function buildFirestorePatchPlan(collection, documents, urlMap, docIdUrlMap, cloudName) {
  const patches = [];
  const sortedDocs = [...documents].sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));

  for (const doc of sortedDocs) {
    const currentUrl = (doc.imageUrl || '').trim();
    if (!currentUrl || isCloudinaryUrl(currentUrl, cloudName)) {
      continue;
    }

    if (currentUrl.startsWith('data:image/')) {
      const nextImageUrl = docIdUrlMap[doc.id];
      if (!nextImageUrl) {
        throw new Error(`Missing Cloudinary mapping for base64 Firestore doc ${collection}/${doc.id}`);
      }
      patches.push({
        collection,
        docId: doc.id,
        nextImageUrl,
        reason: 'data-uri',
      });
    } else if (currentUrl.startsWith('http')) {
      const nextImageUrl = urlMap[currentUrl] || docIdUrlMap[doc.id];
      if (!nextImageUrl) {
        throw new Error(`Missing Cloudinary mapping for external URL on ${collection}/${doc.id}: ${currentUrl}`);
      }
      patches.push({
        collection,
        docId: doc.id,
        nextImageUrl,
        reason: 'external-url',
      });
    }
  }

  return patches;
}
