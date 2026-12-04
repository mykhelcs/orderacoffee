/**
 * Extracts existing menu images (external URLs + Firestore base64 Data URIs),
 * uploads them to Cloudinary (unsigned preset, cafego/menu), updates seed data
 * and demo-store.js, and optionally patches Cloud Firestore `menu` & `menu_items`.
 *
 * Usage:
 *   node scripts/migrate_menu_images_to_cloudinary.mjs --dry-run
 *   node scripts/migrate_menu_images_to_cloudinary.mjs --manifest <path> [--skip-firestore]
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import {
  parseSeedMenuEntries,
  buildUniqueUrlPlan,
  parseDataUriImage,
  isCloudinaryUrl,
  rewriteUrlsInText,
  buildFirestorePatchPlan,
} from './lib/menu_image_migration.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const rootDir = path.resolve(__dirname, '..');

const SEED_DART_PATH = path.join(rootDir, 'lib', 'backend', 'seed', 'seed_menu_data.dart');
const DEMO_STORE_PATH = path.join(rootDir, 'mobile_pages', 'demo-store.js');
const ENV_PATH = path.join(rootDir, '.env');

function parseArgs(argv) {
  const args = {
    dryRun: false,
    skipFirestore: false,
    skipCode: false,
    manifestPath: null,
  };
  for (let i = 0; i < argv.length; i++) {
    const token = argv[i];
    if (token === '--dry-run') args.dryRun = true;
    else if (token === '--skip-firestore') args.skipFirestore = true;
    else if (token === '--skip-code') args.skipCode = true;
    else if (token === '--manifest' && argv[i + 1]) {
      args.manifestPath = path.resolve(argv[++i]);
    }
  }
  return args;
}

function loadEnv() {
  const env = {};
  if (fs.existsSync(ENV_PATH)) {
    const content = fs.readFileSync(ENV_PATH, 'utf8');
    for (const line of content.split(/\r?\n/)) {
      const trimmed = line.trim();
      if (!trimmed || trimmed.startsWith('#')) continue;
      const eqIdx = trimmed.indexOf('=');
      if (eqIdx === -1) continue;
      const key = trimmed.slice(0, eqIdx).trim();
      let val = trimmed.slice(eqIdx + 1).trim();
      if ((val.startsWith('"') && val.endsWith('"')) || (val.startsWith("'") && val.endsWith("'"))) {
        val = val.slice(1, -1);
      }
      env[key] = val;
    }
  }
  return { ...env, ...process.env };
}

function loadManifest(manifestPath) {
  if (!manifestPath || !fs.existsSync(manifestPath)) {
    return { urlMap: {}, docIdUrlMap: {}, firestorePatches: [] };
  }
  const parsed = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
  return {
    urlMap: parsed.urlMap || {},
    docIdUrlMap: parsed.docIdUrlMap || {},
    firestorePatches: parsed.firestorePatches || [],
  };
}

function saveManifest(manifestPath, manifest) {
  if (!manifestPath) return;
  fs.mkdirSync(path.dirname(manifestPath), { recursive: true });
  fs.writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
}

async function fetchFirestoreCollection(projectId, collection) {
  const docs = [];
  let pageToken = '';
  while (true) {
    const qs = new URLSearchParams({ pageSize: '100' });
    if (pageToken) qs.set('pageToken', pageToken);
    const url = `https://firestore.googleapis.com/v1/projects/${projectId}/databases/(default)/documents/${collection}?${qs}`;
    const res = await fetch(url);
    if (!res.ok) {
      throw new Error(`Failed to fetch Firestore collection ${collection}: HTTP ${res.status} ${await res.text()}`);
    }
    const data = await res.json();
    for (const rawDoc of data.documents || []) {
      const docId = rawDoc.name.split('/').pop();
      docs.push({
        id: docId,
        name: rawDoc.fields?.name?.stringValue || docId,
        imageUrl: rawDoc.fields?.imageUrl?.stringValue || '',
      });
    }
    if (!data.nextPageToken) break;
    pageToken = data.nextPageToken;
  }
  return docs;
}

async function downloadImageBytes(sourceUrl) {
  const res = await fetch(sourceUrl);
  if (!res.ok) {
    throw new Error(`Download failed (HTTP ${res.status}) for ${sourceUrl}`);
  }
  const contentType = (res.headers.get('content-type') || 'image/jpeg').split(';')[0].trim().toLowerCase();
  if (!contentType.startsWith('image/')) {
    throw new Error(`Unexpected content-type "${contentType}" for ${sourceUrl}`);
  }
  const arrayBuffer = await res.arrayBuffer();
  const bytes = Buffer.from(arrayBuffer);
  if (bytes.length === 0) {
    throw new Error(`Downloaded empty body for ${sourceUrl}`);
  }
  return { bytes, mimeType: contentType };
}

async function uploadBytesToCloudinary({ bytes, mimeType, filename, cloudName, uploadPreset, folder }) {
  const endpoint = `https://api.cloudinary.com/v1_1/${cloudName}/image/upload`;
  const form = new FormData();
  form.append('upload_preset', uploadPreset);
  form.append('folder', folder);
  form.append('file', new Blob([bytes], { type: mimeType }), filename);

  const res = await fetch(endpoint, { method: 'POST', body: form });
  const text = await res.text();
  if (!res.ok) {
    let detail = text;
    try {
      const json = JSON.parse(text);
      detail = json?.error?.message || text;
    } catch (_) {}
    throw new Error(`Cloudinary upload failed for ${filename} (HTTP ${res.status}): ${detail}`);
  }

  const decoded = JSON.parse(text);
  const secureUrl = (decoded.secure_url || '').trim();
  if (!isCloudinaryUrl(secureUrl, cloudName)) {
    throw new Error(`Invalid Cloudinary secure_url returned for ${filename}: ${secureUrl}`);
  }
  return {
    secureUrl,
    publicId: decoded.public_id || '',
    bytes: decoded.bytes || bytes.length,
  };
}

async function signInAdmin(apiKey, email, password) {
  const url = `https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${apiKey}`;
  const res = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email, password, returnSecureToken: true }),
  });
  const data = await res.json();
  if (!res.ok) {
    throw new Error(`Firebase Auth sign-in failed: ${data?.error?.message || JSON.stringify(data)}`);
  }
  return data.idToken;
}

async function patchFirestoreImageUrl({ projectId, idToken, collection, docId, nextImageUrl }) {
  const url =
    `https://firestore.googleapis.com/v1/projects/${projectId}/databases/(default)/documents/` +
    `${collection}/${encodeURIComponent(docId)}?updateMask.fieldPaths=imageUrl&updateMask.fieldPaths=updatedAt`;

  const res = await fetch(url, {
    method: 'PATCH',
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${idToken}`,
    },
    body: JSON.stringify({
      fields: {
        imageUrl: { stringValue: nextImageUrl },
        updatedAt: { timestampValue: new Date().toISOString() },
      },
    }),
  });
  if (!res.ok) {
    throw new Error(`Firestore PATCH failed for ${collection}/${docId} (HTTP ${res.status}): ${await res.text()}`);
  }
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const env = loadEnv();

  const cloudName = (env.CLOUDINARY_CLOUD_NAME || '').trim();
  const uploadPreset = (env.CLOUDINARY_UPLOAD_PRESET || '').trim();
  const baseFolder = (env.CLOUDINARY_FOLDER || 'cafego').trim() || 'cafego';
  const menuFolder = `${baseFolder}/menu`;
  const projectId = (env.FIREBASE_PROJECT_ID || 'coughfee-app').trim();

  if (!cloudName || !uploadPreset) {
    throw new Error('Missing CLOUDINARY_CLOUD_NAME or CLOUDINARY_UPLOAD_PRESET in .env');
  }

  console.log('==============================================================');
  console.log('  CafeGO Menu Images -> Cloudinary Migration');
  console.log('==============================================================');
  console.log(`• Mode              : ${args.dryRun ? 'DRY RUN (no uploads/writes)' : 'EXECUTE'}`);
  console.log(`• Cloudinary Cloud  : ${cloudName}`);
  console.log(`• Upload Preset     : ${uploadPreset}`);
  console.log(`• Target Folder     : ${menuFolder}`);
  console.log(`• Firebase Project  : ${projectId}`);

  // 1. Parse seed_menu_data.dart
  const seedDart = fs.readFileSync(SEED_DART_PATH, 'utf8');
  const seedEntries = parseSeedMenuEntries(seedDart);
  const urlPlan = buildUniqueUrlPlan(seedEntries, cloudName);

  // 2. Fetch live Firestore menu & menu_items
  const menuDocs = await fetchFirestoreCollection(projectId, 'menu');
  const menuItemsDocs = await fetchFirestoreCollection(projectId, 'menu_items');

  // Discover any extra external URLs or data URIs in Firestore
  const seenUrls = new Set(urlPlan.map((u) => u.sourceUrl));
  const dataUriDocs = [];
  for (const doc of [...menuDocs, ...menuItemsDocs]) {
    const img = (doc.imageUrl || '').trim();
    if (!img || isCloudinaryUrl(img, cloudName)) continue;
    if (img.startsWith('data:image/')) {
      if (!dataUriDocs.some((d) => d.id === doc.id)) {
        dataUriDocs.push(doc);
      }
    } else if (img.startsWith('http') && !seenUrls.has(img)) {
      seenUrls.add(img);
      urlPlan.push({
        sourceUrl: img,
        canonicalId: doc.id,
        filename: `${doc.id}.jpg`,
        itemIds: [doc.id],
      });
    }
  }
  dataUriDocs.sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));

  console.log(`\nPlan Summary:`);
  console.log(`• Seed menu entries              : ${seedEntries.length}`);
  console.log(`• Unique external URLs to upload : ${urlPlan.length}`);
  console.log(`• Firestore base64 docs to upload: ${dataUriDocs.length}`);
  console.log(`• Total Cloudinary uploads       : ${urlPlan.length + dataUriDocs.length}`);
  console.log(`• Live Firestore menu docs       : ${menuDocs.length}`);
  console.log(`• Live Firestore menu_items docs : ${menuItemsDocs.length}`);

  if (args.dryRun) {
    console.log('\n[Dry Run] External URLs:');
    for (const item of urlPlan) {
      console.log(`  - ${item.filename} (${item.itemIds.join(', ')}) <- ${item.sourceUrl}`);
    }
    console.log('\n[Dry Run] Firestore base64 documents:');
    for (const doc of dataUriDocs) {
      const parsed = parseDataUriImage(doc.imageUrl, doc.name, doc.id);
      console.log(`  - ${parsed.filename} (menu/${doc.id} "${doc.name}", ${parsed.bytes.length} bytes, ${parsed.mimeType})`);
    }
    console.log('\nDry run complete. No files, Cloudinary assets, or Firestore docs were modified.');
    return;
  }

  const manifest = loadManifest(args.manifestPath);

  // 3. Extract & upload unique external URLs in memory
  console.log(`\n[1/4] Uploading ${urlPlan.length} unique external images to Cloudinary (${menuFolder})...`);
  for (let i = 0; i < urlPlan.length; i++) {
    const entry = urlPlan[i];
    if (isCloudinaryUrl(manifest.urlMap[entry.sourceUrl], cloudName)) {
      console.log(`  [${i + 1}/${urlPlan.length}] CACHED ${entry.filename} -> ${manifest.urlMap[entry.sourceUrl]}`);
      continue;
    }

    const { bytes, mimeType } = await downloadImageBytes(entry.sourceUrl);
    const uploaded = await uploadBytesToCloudinary({
      bytes,
      mimeType,
      filename: entry.filename,
      cloudName,
      uploadPreset,
      folder: menuFolder,
    });
    manifest.urlMap[entry.sourceUrl] = uploaded.secureUrl;
    saveManifest(args.manifestPath, manifest);
    console.log(`  [${i + 1}/${urlPlan.length}] OK ${entry.filename} (${bytes.length} B) -> ${uploaded.secureUrl}`);
  }

  // 4. Decode & upload Firestore base64 Data URIs in memory
  console.log(`\n[2/4] Uploading ${dataUriDocs.length} Firestore base64 images to Cloudinary (${menuFolder})...`);
  for (let i = 0; i < dataUriDocs.length; i++) {
    const doc = dataUriDocs[i];
    if (isCloudinaryUrl(manifest.docIdUrlMap[doc.id], cloudName)) {
      console.log(`  [${i + 1}/${dataUriDocs.length}] CACHED ${doc.id} -> ${manifest.docIdUrlMap[doc.id]}`);
      continue;
    }

    const parsed = parseDataUriImage(doc.imageUrl, doc.name, doc.id);
    const uploaded = await uploadBytesToCloudinary({
      bytes: parsed.bytes,
      mimeType: parsed.mimeType,
      filename: parsed.filename,
      cloudName,
      uploadPreset,
      folder: menuFolder,
    });
    manifest.docIdUrlMap[doc.id] = uploaded.secureUrl;
    saveManifest(args.manifestPath, manifest);
    console.log(`  [${i + 1}/${dataUriDocs.length}] OK ${parsed.filename} (${parsed.bytes.length} B) -> ${uploaded.secureUrl}`);
  }

  // 5. Rewrite code files
  if (!args.skipCode) {
    console.log('\n[3/4] Updating source files with Cloudinary secure_urls...');
    const seedResult = rewriteUrlsInText(seedDart, manifest.urlMap, { strictNoUnsplash: true });
    fs.writeFileSync(SEED_DART_PATH, seedResult.updatedText, 'utf8');
    console.log(`  ✔ Updated ${path.relative(rootDir, SEED_DART_PATH)} (${seedResult.replacementCount} URL replacements)`);

    if (fs.existsSync(DEMO_STORE_PATH)) {
      const demoJs = fs.readFileSync(DEMO_STORE_PATH, 'utf8');
      const demoResult = rewriteUrlsInText(demoJs, manifest.urlMap, { strictNoUnsplash: true });
      fs.writeFileSync(DEMO_STORE_PATH, demoResult.updatedText, 'utf8');
      console.log(`  ✔ Updated ${path.relative(rootDir, DEMO_STORE_PATH)} (${demoResult.replacementCount} URL replacements)`);
    }
  }

  // 6. Compute & apply Firestore patch plan
  const menuPatches = buildFirestorePatchPlan('menu', menuDocs, manifest.urlMap, manifest.docIdUrlMap, cloudName);
  const menuItemsPatches = buildFirestorePatchPlan('menu_items', menuItemsDocs, manifest.urlMap, manifest.docIdUrlMap, cloudName);
  const allPatches = [...menuPatches, ...menuItemsPatches];
  manifest.firestorePatches = allPatches;
  saveManifest(args.manifestPath, manifest);

  console.log(`\n[4/4] Firestore patch plan: ${menuPatches.length} docs in menu + ${menuItemsPatches.length} docs in menu_items`);

  if (args.skipFirestore) {
    console.log('  ℹ Skipping Firestore REST updates (--skip-firestore set). Patch plan saved to manifest.');
    return;
  }

  const apiKey = (env.FIREBASE_WEB_API_KEY || '').trim();
  const adminEmail = (env.ADMIN_EMAIL || '').trim();
  const adminPassword = (env.ADMIN_PASSWORD || '').trim();

  if (!apiKey || !adminEmail || !adminPassword) {
    console.log('  ℹ ADMIN_EMAIL / ADMIN_PASSWORD not configured in environment.');
    console.log('  ℹ Patch plan has been written to the manifest for authenticated Firestore sync.');
    return;
  }

  const idToken = await signInAdmin(apiKey, adminEmail, adminPassword);
  for (let i = 0; i < allPatches.length; i++) {
    const p = allPatches[i];
    await patchFirestoreImageUrl({
      projectId,
      idToken,
      collection: p.collection,
      docId: p.docId,
      nextImageUrl: p.nextImageUrl,
    });
    console.log(`  [${i + 1}/${allPatches.length}] PATCHED ${p.collection}/${p.docId}`);
  }

  console.log('\n✔ Migration completed successfully!');
}

main().catch((err) => {
  console.error('❌ Migration failed:', err.message || err);
  process.exit(1);
});
