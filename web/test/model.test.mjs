import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  appLink,
  parseHistoryPage,
  parseProject,
  parseSpot,
  parseStabilisationPage,
  parseViewerUrl,
  viewerUrl,
} from '../model.mjs';

const projectId = '11111111-1111-4111-8111-111111111111';
const spotId = '22222222-2222-4222-8222-222222222222';
const observationId = '33333333-3333-4333-8333-333333333333';

test('query links support any HTTPS project domain and an optional spot', () => {
  const page = 'https://viewer.example/';
  const project = 'https://photos.example.org/field';
  assert.deepEqual(parseViewerUrl(viewerUrl(page, project)), {
    projectUrl: project,
    spotId: null,
  });
  assert.deepEqual(parseViewerUrl(viewerUrl(page, project, spotId)), {
    projectUrl: project,
    spotId,
  });
});

test('app links carry the same project and spot as the web page', () => {
  assert.equal(
    appLink('https://photos.example.org/field', spotId),
    'oxbow://open?projectUrl=https%3A%2F%2Fphotos.example.org%2Ffield&spotId=22222222-2222-4222-8222-222222222222',
  );
});

test('malformed and credential-bearing query links are rejected', () => {
  for (const url of [
    `https://viewer.example/?spotId=${spotId}`,
    `https://viewer.example/?projectUrl=http%3A%2F%2Fexample.org`,
    `https://viewer.example/?projectUrl=https%3A%2F%2Fuser%3Apass%40example.org`,
    `https://viewer.example/?projectUrl=https%3A%2F%2Fexample.org%2F%3Ftoken%3Dsecret`,
    `https://viewer.example/?projectUrl=https%3A%2F%2Fexample.org&spotId=wrong`,
    `https://viewer.example/?projectUrl=https%3A%2F%2Fexample.org&projectUrl=https%3A%2F%2Fother.org`,
  ]) {
    assert.throws(() => parseViewerUrl(url), Error);
  }
});

test('project, spot and history must match their expected identity', () => {
  const project = parseProject({
    apiVersion: 1,
    installationId: projectId,
    name: ' Meadow ',
    map: {
      tileUrl: 'https://tile.example.org/{z}/{x}/{y}.png',
      attribution: 'Map contributors',
    },
  });
  assert.equal(project.name, 'Meadow');
  const spot = parseSpot(
    {
      spotId,
      observationId,
      name: 'Oak',
      position: { latitude: 54, longitude: -2 },
      capturedAt: '2026-12-12T12:00:00Z',
    },
    spotId,
  );
  assert.equal(spot.latitude, 54);
  const history = parseHistoryPage(
    {
      installationId: projectId,
      spotId,
      observations: [
        {
          observationId,
          capturedAt: '2026-12-12T12:00:00Z',
          image: { checksum: 'a'.repeat(64), length: 200, mediaType: 'image/jpeg' },
        },
      ],
      nextCursor: null,
    },
    projectId,
    spotId,
  );
  assert.equal(history.observations.length, 1);
  assert.throws(() => parseHistoryPage({ ...history, installationId: spotId }, projectId, spotId));
  assert.throws(() => parseSpot({ ...spot, position: { latitude: 999, longitude: -2 } }, spotId));
});

test('spot alignment status uses the published default and ready results', () => {
  const project = parseProject({
    apiVersion: 1,
    installationId: projectId,
    name: 'Meadow',
    map: { tileUrl: 'https://tile.example.org/{z}/{x}/{y}.png', attribution: 'Map contributors' },
    stabilisation: { enabled: true, methods: ['sift_similarity'], defaultMethod: 'sift_similarity' },
  });
  assert.equal(project.stabilisation.defaultMethod, 'sift_similarity');
  const status = parseStabilisationPage({
    installationId: projectId,
    spotId,
    methods: ['sift_similarity'],
    defaultMethod: 'sift_similarity',
    observations: [
      { observationId, methods: { sift_similarity: { state: 'ready', checksum: 'b'.repeat(64) } } },
      { observationId: projectId, methods: { sift_similarity: { state: 'failed', checksum: null } } },
    ],
    nextCursor: null,
  }, projectId, spotId);
  assert.deepEqual([...status.ready], [observationId]);
  assert.throws(() => parseStabilisationPage({
    installationId: spotId, spotId, methods: [], defaultMethod: 'original', observations: [], nextCursor: null,
  }, projectId, spotId));
});
