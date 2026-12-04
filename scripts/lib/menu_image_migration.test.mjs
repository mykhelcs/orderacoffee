import test from 'node:test';
import assert from 'node:assert/strict';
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
  slugifyFilename,
} from './menu_image_migration.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const rootDir = path.resolve(__dirname, '..', '..');

test('parseSeedMenuEntries extracts all 37 menu items in deterministic declaration order', () => {
  const seedPath = path.join(rootDir, 'lib', 'backend', 'seed', 'seed_menu_data.dart');
  const dartSource = fs.readFileSync(seedPath, 'utf8');

  const entries = parseSeedMenuEntries(dartSource);
  assert.equal(entries.length, 37);
  assert.equal(entries[0].id, 'cappuccino');
  assert.equal(entries[0].name, 'Cappuccino');
  assert.ok(entries[0].imageUrl.startsWith('https://'));
  assert.equal(entries[entries.length - 1].id, 'cafego-canvas-tote');
});

test('buildUniqueUrlPlan deduplicates shared URLs deterministically', () => {
  const entries = [
    { id: 'spanish-latte', name: 'Spanish Latte', imageUrl: 'https://images.unsplash.com/photo-1?w=600' },
    { id: 'cappuccino', name: 'Cappuccino', imageUrl: 'https://images.unsplash.com/photo-2?w=600' },
    { id: 'cafego-barista-mug', name: 'Mug', imageUrl: 'https://images.unsplash.com/photo-1?w=600' },
  ];

  const plan = buildUniqueUrlPlan(entries, 'dtom7mrnv');
  assert.equal(plan.length, 2);
  assert.deepEqual(plan[0], {
    sourceUrl: 'https://images.unsplash.com/photo-1?w=600',
    canonicalId: 'spanish-latte',
    filename: 'spanish-latte.jpg',
    itemIds: ['spanish-latte', 'cafego-barista-mug'],
  });
  assert.deepEqual(plan[1], {
    sourceUrl: 'https://images.unsplash.com/photo-2?w=600',
    canonicalId: 'cappuccino',
    filename: 'cappuccino.jpg',
    itemIds: ['cappuccino'],
  });
});

test('buildUniqueUrlPlan skips URLs already hosted on target Cloudinary cloud', () => {
  const entries = [
    {
      id: 'cappuccino',
      name: 'Cappuccino',
      imageUrl: 'https://res.cloudinary.com/dtom7mrnv/image/upload/v1/cafego/menu/cappuccino.jpg',
    },
    {
      id: 'latte',
      name: 'Latte',
      imageUrl: 'https://images.unsplash.com/photo-latte?w=600',
    },
  ];

  const plan = buildUniqueUrlPlan(entries, 'dtom7mrnv');
  assert.equal(plan.length, 1);
  assert.equal(plan[0].canonicalId, 'latte');
});

test('parseDataUriImage decodes valid base64 image data URIs and rejects invalid ones', () => {
  const sampleBytes = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]);
  const dataUri = `data:image/jpeg;base64,${sampleBytes.toString('base64')}`;

  const parsed = parseDataUriImage(dataUri, 'Carrot Cake', 'Sr4Vb8FQrdnypCEZJH0L');
  assert.equal(parsed.mimeType, 'image/jpeg');
  assert.equal(parsed.extension, 'jpg');
  assert.equal(parsed.filename, 'carrot-cake-sr4vb8fqrdnypcezjh0l.jpg');
  assert.deepEqual(parsed.bytes, sampleBytes);

  const pngUri = `data:image/png;base64,${Buffer.from([1, 2, 3]).toString('base64')}`;
  const parsedPng = parseDataUriImage(pngUri, 'Matcha', 'abc123');
  assert.equal(parsedPng.extension, 'png');
  assert.equal(parsedPng.filename, 'matcha-abc123.png');

  assert.throws(() => parseDataUriImage('https://example.com/a.jpg', 'x', '1'), /Invalid image data URI/);
  assert.throws(() => parseDataUriImage('data:text/plain;base64,SGVsbG8=', 'x', '1'), /Invalid image data URI/);
  assert.throws(() => parseDataUriImage('data:image/jpeg;base64,', 'x', '1'), /empty base64/i);
});

test('isCloudinaryUrl strictly matches the target cloud name over HTTPS', () => {
  assert.equal(
    isCloudinaryUrl('https://res.cloudinary.com/dtom7mrnv/image/upload/v123/cafego/menu/a.jpg', 'dtom7mrnv'),
    true,
  );
  assert.equal(
    isCloudinaryUrl('https://res.cloudinary.com/othercloud/image/upload/v123/a.jpg', 'dtom7mrnv'),
    false,
  );
  assert.equal(isCloudinaryUrl('https://images.unsplash.com/photo-1', 'dtom7mrnv'), false);
  assert.equal(isCloudinaryUrl('data:image/jpeg;base64,AAAA', 'dtom7mrnv'), false);
  assert.equal(isCloudinaryUrl('', 'dtom7mrnv'), false);
});

test('rewriteUrlsInText replaces all mapped URLs deterministically and enforces strict Unsplash check', () => {
  const input = [
    "imageUrl: 'https://images.unsplash.com/photo-a?w=600',",
    "imageUrl: 'https://images.unsplash.com/photo-b?w=600',",
    "imageUrl: 'https://images.unsplash.com/photo-a?w=600',",
  ].join('\n');

  const urlMap = {
    'https://images.unsplash.com/photo-a?w=600': 'https://res.cloudinary.com/dtom7mrnv/image/upload/v1/cafego/menu/a.jpg',
    'https://images.unsplash.com/photo-b?w=600': 'https://res.cloudinary.com/dtom7mrnv/image/upload/v1/cafego/menu/b.jpg',
  };

  const { updatedText, replacementCount } = rewriteUrlsInText(input, urlMap, { strictNoUnsplash: true });
  assert.equal(replacementCount, 3);
  assert.ok(!updatedText.includes('images.unsplash.com'));
  assert.equal(
    updatedText.match(/res\.cloudinary\.com\/dtom7mrnv\/image\/upload\/v1\/cafego\/menu\/a\.jpg/g)?.length,
    2,
  );

  // Strict check throws if an unmapped Unsplash URL remains
  assert.throws(
    () =>
      rewriteUrlsInText(
        "imageUrl: 'https://images.unsplash.com/photo-unmapped?w=600'",
        urlMap,
        { strictNoUnsplash: true },
      ),
    /Unmapped Unsplash URL/,
  );
});

test('buildFirestorePatchPlan computes minimal deterministic patches for external and base64 docs', () => {
  const docs = [
    {
      id: 'cappuccino',
      name: 'Cappuccino',
      imageUrl: 'https://images.unsplash.com/photo-cap?w=600',
    },
    {
      id: 'Sr4Vb8FQrdnypCEZJH0L',
      name: 'Carrot Cake',
      imageUrl: 'data:image/jpeg;base64,AAAA',
    },
    {
      id: 'already-migrated',
      name: 'Already Migrated',
      imageUrl: 'https://res.cloudinary.com/dtom7mrnv/image/upload/v1/cafego/menu/done.jpg',
    },
  ];

  const urlMap = {
    'https://images.unsplash.com/photo-cap?w=600':
      'https://res.cloudinary.com/dtom7mrnv/image/upload/v1/cafego/menu/cappuccino.jpg',
  };
  const docIdUrlMap = {
    Sr4Vb8FQrdnypCEZJH0L:
      'https://res.cloudinary.com/dtom7mrnv/image/upload/v1/cafego/menu/carrot-cake.jpg',
  };

  const patches = buildFirestorePatchPlan('menu', docs, urlMap, docIdUrlMap, 'dtom7mrnv');
  assert.deepEqual(patches, [
    {
      collection: 'menu',
      docId: 'Sr4Vb8FQrdnypCEZJH0L',
      nextImageUrl: 'https://res.cloudinary.com/dtom7mrnv/image/upload/v1/cafego/menu/carrot-cake.jpg',
      reason: 'data-uri',
    },
    {
      collection: 'menu',
      docId: 'cappuccino',
      nextImageUrl: 'https://res.cloudinary.com/dtom7mrnv/image/upload/v1/cafego/menu/cappuccino.jpg',
      reason: 'external-url',
    },
  ]);
});

test('slugifyFilename normalizes arbitrary names deterministically', () => {
  assert.equal(slugifyFilename('Carrot Cake', 'Sr4Vb8FQrdnypCEZJH0L', 'jpg'), 'carrot-cake-sr4vb8fqrdnypcezjh0l.jpg');
  assert.equal(slugifyFilename('  Café & Crème! ', '123', 'png'), 'caf-cr-me-123.png');
});
